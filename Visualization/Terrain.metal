#include <metal_stdlib>
using namespace metal;

namespace cogTerrain {
struct Frame {
	float4x4 transform;
	float4 scene, grid, track, light, instruments, bars, display;
};
struct Vertex {
	float4 position [[position]];
	float3 world;
	float2 uv;
};

float hash(float2 p) {
	float3 q = fract(p.xyx * float3(.1031,.11369,.13787));
	q += dot(q, q.yzx + 19.19);
	return fract((q.x + q.y) * q.z);
}
float noise(float2 p) {
	float2 i = floor(p), f = smoothstep(0.f, 1.f, fract(p));
	return mix(mix(hash(i),hash(i+float2(1,0)),f.x),
	           mix(hash(i+float2(0,1)),hash(i+1),f.x),f.y);
}
float3 accent(constant Frame &f) {
	float3 base = f.scene.y == 0 ? float3(.08,.82,1) :
	              f.scene.y == 1 ? float3(.96,.65,.34) :
	              f.scene.y == 2 ? float3(.52,.34,1) : float3(.75,.81,.88);
	if (any(f.light.xyz > 0)) base = mix(base, f.light.xyz, f.scene.y == 3 ? .24 : .78);
	return base + f.track.w * float3(.14,.04,-.08);
}

float3 laneColor(uint lane, constant Frame &f) {
	constexpr float3 palette[] = {float3(.15,.91,1),float3(1,.28,.53),float3(1,.67,.12),float3(.45,.36,1)};
	return mix(palette[lane],accent(f),f.scene.y==3 ? .86 : .25);
}

vertex Vertex sky(uint id [[vertex_id]]) {
	float2 uv = float2((id<<1)&2, id&2);
	return {float4(uv*2-1,.99999,1),float3(0),uv};
}
fragment float4 atmosphere(Vertex v [[stage_in]], constant Frame &f [[buffer(0)]]) {
	float2 p = v.uv;
	float t = f.scene.z;
	float3 a = accent(f);
	if (f.scene.x==4 || f.scene.x==6) {
		float2 point = p*float2(f.display.x,1);
		float fog = noise(point*4+t*.018)*noise(point*11);
		float2 stars = point*310;
		float dust = step(.998,hash(floor(stars)))*saturate(1-2*length(fract(stars)-.5));
		float3 skyColor = float3(.004,.006,.023)+a*fog*(f.scene.y==2 ? .29 : .13)+dust;
		return float4(skyColor,1);
	}
	if (f.scene.x==2) return float4(a*.026,1);
	float horizon = exp(-5*abs(p.y-.49));
	float3 color = float3(.015,.023,.065) + a * horizon * .34;
	if (f.scene.y == 0) {
		color += float3(.7,.05,.29)*horizon;
		float d = length((p-float2(.62,.77))*float2(f.display.x,1));
		color += float3(1,.32,.06)*(.22*exp(-12*d)+(1-smoothstep(.082,.084,d))*step(.16,fract(p.y*92)));
		float2 stars = p*float2(360,218);
		color += step(.996,hash(floor(stars)))*saturate(1-2*length(fract(stars)-.5));
	} else if (f.scene.y == 1) {
		float clouds = noise(p*float2(6,14)+t*.016);
		if (f.scene.w > 0) clouds += .35*noise(p*float2(18,41)+t*.024);
		color += mix(float3(.08,.27,.49),float3(.82,.78,.69),horizon);
		color += .27*smoothstep(.55,1.f,clouds) + a*exp(-12*length(p-float2(.65,.79)));
	} else if (f.scene.y == 2) {
		color += .18*a*noise(p*5+t*.035);
	} else {
		color = float3(.07)+a*(.08+.24*horizon);
	}
	if (f.scene.x==5) {
		float ground = .49+.10*noise(float2(p.x*16, t*.12))+.04*noise(float2(p.x*40,t*.18));
		float3 land = mix(float3(.012,.016,.036),a*.36,smoothstep(.18,ground,p.y));
		return float4(mix(land,color,smoothstep(ground,ground+.007,p.y)),1);
	}
	// Vocal ribbons and small points of light follow independent activity curves.
	float curtain = .83+.06*sin(9*p.x+t*.32)+.045*sin(p.x*18-t*.44);
	color += f.instruments.x * float3(.14,.92,.65) * exp(-14*abs(p.y-curtain)) *
	         (.35+.65*noise(float2(p.x*95,t*.27)));
	float2 dust = (p-float2(.002,.023)*t)*float2(68,40);
	color += f.instruments.w * step(.94-.08*f.scene.w,hash(floor(dust))) *
	         exp(-14*length(fract(dust)-.5))*(a+.35);
	return float4(color,1);
}

vertex Vertex surface(uint id [[vertex_id]], constant Frame &f [[buffer(0)]],
                      device const float *history [[buffer(1)]], device const float *wave [[buffer(2)]]) {
	uint n = uint(f.grid.z);
	float2 uv = float2(id%(n+1), id/(n+1))/float(n);
	float x = uv.x*2-1, t = f.scene.z;
	// Put the newest sound at the playhead, in front of the camera.
	float age = clamp(abs(uv.y*32-6)*4.85-f.grid.y,0.f,126.99f);
	float bin = uv.x*127;
	uint band = uint(bin);
	uint row = (uint(f.grid.x)+128-uint(age))%128;
	uint previous = ((row+127)%128)*128;
	uint next = min(band+1,127u);
	float live = mix(mix(history[row*128+band],history[row*128+next],fract(bin)),
	                 mix(history[previous+band],history[previous+next],fract(bin)),fract(age));
	float h = live*3.25*(1-.46*uv.y);
	if (f.scene.x==2) {
		float angle = uv.x*6.2831853;
		float z = 12-uv.y*52;
		float signal = wave[uint(2047*abs(2*uv.x-1))];
		float radius = 4.4+.62*signal+.52*sin(angle*5+z*.35+t)+live*.84;
		float2 bend = float2(sin(z*.14+t*.28),cos(z*.18+t*.21))*1.1;
		float3 wall = float3(bend+radius*float2(cos(angle),sin(angle))+float2(0,.85),z);
		return {f.transform*float4(wall,1),float3(live,signal,z),uv};
	}
	if (f.scene.x==5) {
		float lane = min(3.999f,uv.x*4);
		float sample = min(255.f,uv.y*256);
		uint i = uint(sample), j = uint(lane)*256+i;
		float energy = mix(wave[j],wave[min(j+1,uint(lane)*256+255)],fract(sample));
		// Keep narrow beat markers visible even with the coarsest mesh.
		float beat = 0;
		int reach = int(ceil(255/f.grid.z));
		for (int d = -reach; d <= reach; ++d) {
			int k = clamp(int(i)+d,0,255);
			beat += wave[1024+k]*saturate(1-abs(sample-k)/reach);
		}
		// Leave a dark gap at lane boundaries, even when both neighbors peak.
		float across = abs(fract(lane)-.5);
		float ridge = 1-smoothstep(.04,.44,across);
		float3 road = float3(x*5,.02+ridge*energy*1.68,8-uv.y*32);
		return {f.transform*float4(road,1),float3(energy,beat,road.z),uv};
	}
	if (f.scene.x == 1) {
		// The playhead crosses the center valley at z = 0. Future terrain
		// approaches it at two world units per second.
		float z = uv.y*32-6;
		float sampleIndex = clamp((f.track.x + z*f.track.y)*2047,0.f,2047.f);
		uint i = uint(sampleIndex);
		float envelope = mix(wave[i],wave[min(i+1,2047u)],fract(sampleIndex));
		float along = sampleIndex*.09;
		float crags = noise(float2(x*7,along));
		crags += .45*noise(float2(x*19,along*3));
		float rolling = noise(float2(x*7,abs(uv.y*32-6)*.44-t*2.72));
		float slope = smoothstep(.04,.78,abs(x));
		float recent = (.13+slope*(.75+rolling))*(.44+live*2.5);
		float mapped = (.13+slope*(.75+crags))*(.44+envelope*2.5);
		h = mix(recent,mapped,f.grid.w)*(1+f.track.z*.4);
		h += slope*f.instruments.z*(.45+.34*sin(t*5+uv.y*14));
		h += .13*f.instruments.y*sin(5*length(float2(x*10,z))-t*13);
	}
	float3 world = float3(x*13,h,6-uv.y*32);
	return {f.transform*float4(world,1),world,uv};
}

fragment float4 ground(Vertex v [[stage_in]], constant Frame &f [[buffer(0)]]) {
	float3 a = accent(f);
	if (f.scene.x==2) {
		float2 grid = float2(v.uv.x*24, v.uv.y*30+f.scene.z*2);
		float2 edge = abs(fract(grid-.5)-.5)/max(fwidth(grid),.001);
		float glow = exp(-min(edge.x,edge.y)*.66);
		float3 hue = mix(a,f.scene.y==3 ? a : a.zxy,.5+.5*sin(12.566*v.uv.x+f.scene.z));
		float pulse = .5+.5*cos(grid.y*.77);
		float3 wall = hue*(.12+glow*(.65+v.world.x)+pulse*.29+abs(v.world.y)*.35);
		return float4(wall*smoothstep(0.f,.54f,1-v.uv.y),1);
	}
	if (f.scene.x==5) {
		float lane = min(3.999f,v.uv.x*4);
		float d = abs(fract(lane)-.5);
		// Same instrument colors as the 2D Track Map and the meter legend.
		constexpr float3 palette[] = {float3(1,.42,.62),float3(1,.66,.25),float3(.38,.62,1),float3(.50,.85,.55)};
		float3 hue = mix(palette[uint(lane)],a,.09);
		float bar = min(min(abs(v.world.z+2*f.bars.x),abs(v.world.z+2*f.bars.y)),
		                min(abs(v.world.z+2*f.bars.z),abs(v.world.z+2*f.bars.w)));
		float energy = smoothstep(.025,.98,v.world.x);
		float width = .065+.34*sqrt(energy);
		float ribbon = 1-smoothstep(width-.04,width+.02,d);
		float rail = exp(-52*abs(d-.46));
		float now = exp(-4*abs(v.world.z));
		float ridge = exp(-16*d);
		float contours = .5+.5*cos(12*v.world.z-48*f.scene.z);
		float3 road = float3(.024,.033,.056)+hue*(.055+.19*rail);
		float3 lit = hue*(.54+.42*ridge+.4*now)+.25*ridge+.18*contours;
		if (f.scene.y==0) lit += hue*(.26+.38*exp(-45*abs(d-width)));
		if (f.scene.y==1) lit *= .76+.38*smoothstep(-.35,.35,fract(lane)-.5);
		if (f.scene.y==2) lit += hue.zxy*.34*contours;
		if (f.scene.y==3) lit = hue*(.7+.48*now)+ridge*.18;
		road += ribbon*sqrt(energy)*lit;
		road += hue*(.12*v.world.y+.19*exp(-14*bar)) + (.58+energy*.42)*(1-smoothstep(.035,.095,abs(v.world.z)));
		return float4(road*(1-smoothstep(.73,1.f,v.uv.y)),1);
	}
	float3 normal = normalize(cross(dfdx(v.world),dfdy(v.world)));
	if (normal.y < 0) normal = -normal;
	float sun = saturate(dot(normal,normalize(float3(-.55,.67,-.48))));
	float height = saturate(v.world.y*.3);
	float2 grid = v.uv*float2(64,80);
	float2 edge = abs(fract(grid-.5)-.5)/max(fwidth(grid),.001);
	float line = 1-smoothstep(.25,1.1,min(edge.x,edge.y));
	float3 color;
	if (f.scene.y == 0) {
		color = float3(.045,.012,.09)+a*sun*.1 + mix(a,float3(1,.1,.48),height)*(.14+line*.98);
	} else if (f.scene.y == 1) {
		float3 rock = mix(float3(.06,.18,.14),float3(.42,.33,.27),height);
		rock = mix(rock,float3(.94,.94,1),smoothstep(.72,1.f,height)*saturate(normal.y));
		color = rock*(.38+1.25*sun)+a*(.07+.22*sun);
	} else if (f.scene.y == 2) {
		float rim = pow(1-abs(normal.y),2.f);
		color = a*(.17+rim*.74) + a.zxy*(.18+height*.68) + .28*line;
	} else {
		color = a*(.11+.58*sun+.18*height);
	}
	float bar = min(min(abs(v.world.z+f.bars.x),abs(v.world.z+f.bars.y)),
	                min(abs(v.world.z+f.bars.z),abs(v.world.z+f.bars.w)));
	color += (a+.2)*(.43*f.light.w*exp(-.18*abs(v.world.z))+.85*exp(-13*bar));
	float fog = smoothstep(.45,1.f,v.uv.y);
	color = mix(color,f.scene.y == 1 ? float3(.74,.78,.81) : a*.27,fog*.92);
	return float4(color,f.scene.y == 2 ? .78 : 1);
}

// A city block is one instanced box. Columns are frequency bands, with
// successive rows receding into the past along the avenues.
vertex Vertex building(uint id [[vertex_id]], uint instance [[instance_id]],
                       constant Frame &f [[buffer(0)]], device const float *history [[buffer(1)]]) {
	constexpr uint corners[] = {0,1,2,2,1,3};
	uint corner = corners[id%6], face = id/6;
	float2 uv = float2(corner&1,corner>>1);
	uint column = instance%32, row = instance/32;
	uint index = ((uint(f.grid.x)+128-row*3)%128)*128 + column*4;
	float level = max(max(history[index],history[index+1]),max(history[index+2],history[index+3]));
	float2 block = float2(column,row);
	float height = .16 + (.65+hash(block)) * (.42+5.7*level*level);
	height *= .46+.54*smoothstep(0.f,7.f,float(row));
	float3 size = float3(.54,height,.59);
	float side = float(face%2);
	float3 box = face<2 ? float3(uv,side) : face<4 ? float3(side,uv.y,uv.x) : float3(uv.x,side,uv.y);
	float3 world = (box-float3(.5,0,.5))*size + float3((float(column)-15.5)*.74,0,1.4-float(row)*.81);
	// One foundation fills the spaces between blocks.
	if (instance == 1024) {
		world = float3((uv.x-.5)*24,-.01,2-uv.y*26);
		face = 6;
	}
	return {f.transform*float4(world,1),world,float2(level,float(face))};
}
fragment float4 facade(Vertex v [[stage_in]], constant Frame &f [[buffer(0)]]) {
	float3 a = accent(f);
	if (v.uv.y == 6) {
		float2 avenue = abs(fract(float2(v.world.x/.74,(v.world.z-1.4)/.81+.5))-.5);
		return float4(a*(.07+.37*exp(-65*min(avenue.x,avenue.y))),1);
	}
	float level = v.uv.x;
	float3 glass = mix(a,a.zxy,saturate(.5+v.world.x*.045));
	if (f.scene.y==1) glass = mix(float3(.23,.46,.67),a,level);
	if (f.scene.y==3) glass = a;
	float2 window = float2((v.uv.y<2 ? v.world.x : v.world.z)*8,v.world.y*7);
	float2 pane = abs(fract(window)-.5);
	float lit = step(hash(floor(window)+floor(v.world.xz)*21),.16+.77*level);
	float mask = 1-smoothstep(.24,.39,max(pane.x,pane.y));
	float3 color = glass*(v.uv.y<2 ? .14 : .06) + float3(.02,.03,.06);
	if (v.uv.y>=4) {
		color += glass*(.29+level*.72);
	} else {
		color += glass*mask*lit*(.5+level);
		if (f.scene.y==0) color += float3(.6,.06,.25)*step(.94,fract(window.y));
		if (f.scene.y==2) color += .4*a.yzx*(.5+.5*sin(v.world.y*4+f.scene.z));
	}
	return float4(mix(color,a*.23,saturate(-v.world.z*.032)),1);
}

struct Star {
	float4 position [[position]];
	float size [[point_size]];
	float3 color;
};
vertex Star star(uint id [[vertex_id]], constant Frame &f [[buffer(0)]],
                 device const float *history [[buffer(1)]], device const float *wave [[buffer(2)]]) {
	float seed = float(id);
	float u = hash(float2(seed,1)), v = hash(float2(seed,2)), w = hash(float2(seed,3));
	float t = f.scene.z;
	uint family = id%4;
	float spectrum = history[uint(f.grid.x)*128+uint(u*127)];
	float3 a = accent(f);
	float3 color;
	float3 pos;
	float power = .18+.82*spectrum;
	if (f.scene.x==6) {
		// Four differential orbits with a shared core. Lane activity
		// widens the arms, and the spectrum scatters stars above the disk.
		float activity = f.instruments[family];
		float r = 7*pow(u,.79);
		float theta = float(family)*1.5707963 + r*.81 + t*(.14+.21/(1+r)) + (v-.5)*(.32+activity*.66);
		pos = float3(cos(theta)*r,(w-.5)*(.32+activity+spectrum*.65),sin(theta)*r);
		pos.y += sin(theta*2+t*.24)*.07*r;
		color = mix(laneColor(family,f),float3(1,.88,.64),exp(-r*.86));
		power = .19+.7*activity+.29*spectrum+.35*f.light.w;
	} else {
		float theta = v*6.2831853 + t*.15;
		float latitude = 2*w-1;
		float radius = 1.1+3.1*u+1.7*spectrum+.95*wave[id%2048];
		theta += 2.4*u+.68*sin(3*theta+latitude*4+t*.3);
		float ring = sqrt(max(0.f,1-latitude*latitude));
		pos = radius*float3(cos(theta)*ring,latitude*.77,sin(theta)*ring);
		pos.y += .75*sin(2*theta+t*.45+4*u);
		pos.x += .83*cos(t*.33+pos.z);
		color = mix(a,a.zxy,.5+.5*latitude)+.11;
	}
	if (f.scene.y==3) color = a;
	if (f.scene.y==1) color = mix(color,float3(1,.79,.55),.53);
	if (f.scene.y==2) color = mix(color,color.yzx,.5+.5*sin(5*u+t));
	float4 clip = f.transform*float4(pos+float3(0,.85,-5),1);
	float size = clamp((39+92*power*w)/max(.25f,clip.w),1.3f,24.f);
	return {clip,size,color*power*(f.scene.x==4 ? 2.45 : 1.35)*(1.6-.3*f.scene.w)};
}
fragment float4 glow(Star v [[stage_in]], float2 p [[point_coord]]) {
	float r = distance(p,float2(.5))*2;
	return float4(v.color,exp(-r*r*4)*.85);
}
}
