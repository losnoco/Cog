// Renders Cog's OpenAPI document with Scalar (ThirdParty/Scalar). Everything
// that would reach Scalar's servers is off, and the page's Content Security
// Policy allows connections to this Cog only.
Scalar.createApiReference('#app', {
	url: '/v1/openapi.yaml',
	// Try requests against the Cog that served this page, at whatever
	// address and port it was opened.
	servers: [{ url: window.location.origin, description: 'This Cog' }],
	authentication: { preferredSecurityScheme: 'bearerAuth' },
	telemetry: false,
	agent: { disabled: true },
	mcp: { disabled: true },
	showDeveloperTools: 'never',
	documentDownloadType: 'yaml',
	metaData: { title: 'Cog Remote Control API' },
});
