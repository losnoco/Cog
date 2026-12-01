//
//  PluginController.swift
//  CogAudio Framework
//
//  Created by Christopher Snowhill on 2/5/22.
//  Copyright 2022 Christopher Snowhill. All rights reserved.
//

@_implementationOnly import CogAudioEngineInternal
import Foundation
import ObjectiveC

@objc(PluginController)
public class PluginController: NSObject, CogPluginController {
	private let sourcesDict = NSMutableDictionary()
	private let containersDict = NSMutableDictionary()
	private let metadataReadersDict = NSMutableDictionary()
	private let metadataWritersDict = NSMutableDictionary()
	private let propertiesReadersByExtensionDict = NSMutableDictionary()
	private let propertiesReadersByMimeTypeDict = NSMutableDictionary()
	private let decodersByExtensionDict = NSMutableDictionary()
	private let decodersByMimeTypeDict = NSMutableDictionary()

	private var configured = false

	private static let sharedInstance = PluginController()

	@objc(sharedPluginController)
	public class func shared() -> (any CogPluginController)! {
		return sharedInstance
	}

	public override init() {
		super.init()
		setup()
		PluginCache.shared.start()
	}

	deinit {
		PluginCache.shared.stop()
	}

	// MARK: - Registry accessors

	@objc public func sources() -> [AnyHashable: Any]? { return sourcesDict as NSDictionary as? [AnyHashable: Any] }
	@objc public func containers() -> [AnyHashable: Any]? { return containersDict as NSDictionary as? [AnyHashable: Any] }
	@objc public func metadataReaders() -> [AnyHashable: Any]? { return metadataReadersDict as NSDictionary as? [AnyHashable: Any] }
	@objc public func metadataWriters() -> [AnyHashable: Any]? { return metadataWritersDict as NSDictionary as? [AnyHashable: Any] }
	@objc public func propertiesReadersByExtension() -> [AnyHashable: Any]? { return propertiesReadersByExtensionDict as NSDictionary as? [AnyHashable: Any] }
	@objc public func propertiesReadersByMimeType() -> [AnyHashable: Any]? { return propertiesReadersByMimeTypeDict as NSDictionary as? [AnyHashable: Any] }
	@objc public func decodersByExtension() -> [AnyHashable: Any]? { return decodersByExtensionDict as NSDictionary as? [AnyHashable: Any] }
	@objc public func decodersByMimeType() -> [AnyHashable: Any]? { return decodersByMimeTypeDict as NSDictionary as? [AnyHashable: Any] }

	// MARK: - Setup

	@objc public func setup() {
		if !configured {
			configured = true

			NotificationCenter.default.addObserver(self, selector: #selector(bundleDidLoad(_:)), name: Bundle.didLoadNotification, object: nil)

			loadPlugins()

			NotificationCenter.default.removeObserver(self, name: Bundle.didLoadNotification, object: nil)

			printPluginInfo()
		}
	}

	@objc private func bundleDidLoad(_ notification: Notification) {
		if let classNames = notification.userInfo?["NSLoadedClasses"] as? [String] {
			registerClassNames(classNames)
		}
	}

	/// Registers the plugin classes among `classNames`, the classes of one
	/// plugin: none of them if any fails its OS version check.
	private func registerClassNames(_ classNames: [String]) {
		for className in classNames {
			if let bundleClass = NSClassFromString(className) as? CogVersionCheck.Type {
				if !bundleClass.shouldLoad(forOSVersion: ProcessInfo.processInfo.operatingSystemVersion) {
					return
				}
			}
		}
		for className in classNames {
			guard let bundleClass = NSClassFromString(className) else { continue }
			if bundleClass.conforms(to: CogContainer.self) { setupContainer(className) }
			if bundleClass.conforms(to: CogDecoder.self) { setupDecoder(className) }
			if bundleClass.conforms(to: CogMetadataReader.self) { setupMetadataReader(className) }
			if bundleClass.conforms(to: CogMetadataWriter.self) { setupMetadataWriter(className) }
			if bundleClass.conforms(to: CogPropertiesReader.self) { setupPropertiesReader(className) }
			if bundleClass.conforms(to: CogSource.self) { setupSource(className) }
		}
	}

	@objc public func loadPlugins(atPath path: String) {
		let dirContents = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
		if dirContents.isEmpty {
			NSLog("Could not read plugins at \(path)")
		}

		for pname in dirContents {
			let ppath = (path as NSString).appendingPathComponent(pname)
			if (pname as NSString).pathExtension == "bundle" {
				if let b = Bundle(path: ppath) {
					b.load()
				}
			}
		}
	}

	#if os(iOS)
	/// iOS loads no code bundles: the plugins are linked into the app
	/// (CogPlugins.framework), so their classes are found among those of the
	/// app's own images: its executable, and the frameworks beside CogAudio's.
	@objc public func loadPlugins() {
		let pluginProtocols: [Protocol] = [
			objc_getProtocol("CogContainer")!, objc_getProtocol("CogDecoder")!,
			objc_getProtocol("CogMetadataReader")!, objc_getProtocol("CogMetadataWriter")!,
			objc_getProtocol("CogPropertiesReader")!, objc_getProtocol("CogSource")!
		]
		let imageName = class_getImageName(PluginController.self)!
		let frameworks = ((String(cString: imageName) as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
		let frameworksPrefix = (frameworks as NSString).appendingPathComponent("/")
		let executable = Bundle.main.executablePath

		var imageCount: UInt32 = 0
		let images = objc_copyImageNames(&imageCount)
		for i in 0..<Int(imageCount) {
			let image = images[i]
			let imageStr = String(cString: image)
			if !imageStr.hasPrefix(frameworksPrefix) && !(executable != nil && imageStr == executable) { continue }
			var classCount: UInt32 = 0
			guard let classNames = objc_copyClassNamesForImage(image, &classCount) else { continue }
			for j in 0..<Int(classCount) {
				let className = String(cString: classNames[j])
				// The runtime's own check, through superclasses: messaging the
				// class would run +initialize on every class of the image.
				var plugin = false
				var cls: AnyClass? = objc_getClass(classNames[j]) as? AnyClass
				while let c = cls, !plugin {
					for proto in pluginProtocols {
						if class_conformsToProtocol(c, proto) {
							plugin = true
							break
						}
					}
					cls = class_getSuperclass(c)
				}
				if plugin {
					registerClassNames([className])
				}
			}
			free(classNames)
		}
		free(images)
	}
	#else
	@objc public func loadPlugins() {
		let paths = NSSearchPathForDirectoriesInDomains(.applicationSupportDirectory, .userDomainMask, true)
		let basePath = (paths.first! as NSString).appendingPathComponent("Cog")

		// An app extension (the Quick Look preview) is itself in the app's
		// PlugIns folder, beside the plugins, rather than holding them.
		if (Bundle.main.bundlePath as NSString).pathExtension == "appex" {
			loadPlugins(atPath: (Bundle.main.bundlePath as NSString).deletingLastPathComponent)
			return
		}

		if let builtIn = Bundle.main.builtInPlugInsPath {
			loadPlugins(atPath: builtIn)
		}
		loadPlugins(atPath: (basePath as NSString).appendingPathComponent("Plugins"))
	}
	#endif

	private func addClass(_ className: String, to dict: NSMutableDictionary, forKey key: String) {
		let list: NSMutableArray
		if let existing = dict[key] as? NSMutableArray {
			list = existing
		} else {
			list = NSMutableArray()
			dict[key] = list
		}
		list.add(className)
	}

	@objc public func setupContainer(_ className: String) {
		guard let container = NSClassFromString(className) else { return }
		if container.responds(to: Selector(("fileTypes"))) {
			for case let fileType as String in (container as? CogContainer.Type)?.fileTypes() ?? [] {
				addClass(className, to: containersDict, forKey: fileType.lowercased())
			}
		}
	}

	@objc public func setupDecoder(_ className: String) {
		guard let decoder = NSClassFromString(className) else { return }
		if decoder.responds(to: Selector(("fileTypes"))) {
			for case let fileType as String in (decoder as? CogDecoder.Type)?.fileTypes() ?? [] {
				addClass(className, to: decodersByExtensionDict, forKey: fileType.lowercased())
			}
		}
		if decoder.responds(to: Selector(("mimeTypes"))) {
			for case let mimeType as String in (decoder as? CogDecoder.Type)?.mimeTypes() ?? [] {
				addClass(className, to: decodersByMimeTypeDict, forKey: mimeType.lowercased())
			}
		}
	}

	@objc public func setupMetadataReader(_ className: String) {
		guard let reader = NSClassFromString(className) else { return }
		if reader.responds(to: Selector(("fileTypes"))) {
			for case let fileType as String in (reader as? CogMetadataReader.Type)?.fileTypes() ?? [] {
				addClass(className, to: metadataReadersDict, forKey: fileType.lowercased())
			}
		}
	}

	@objc public func setupMetadataWriter(_ className: String) {
		guard let writer = NSClassFromString(className) else { return }
		if writer.responds(to: Selector(("fileTypes"))) {
			for case let fileType as String in (writer as? CogMetadataWriter.Type)?.fileTypes() ?? [] {
				addClass(className, to: metadataWritersDict, forKey: fileType.lowercased())
			}
		}
	}

	@objc public func setupPropertiesReader(_ className: String) {
		guard let reader = NSClassFromString(className) else { return }
		if reader.responds(to: Selector(("fileTypes"))) {
			for case let fileType as String in (reader as? CogPropertiesReader.Type)?.fileTypes() ?? [] {
				addClass(className, to: propertiesReadersByExtensionDict, forKey: fileType.lowercased())
			}
		}
		if reader.responds(to: Selector(("mimeTypes"))) {
			for case let mimeType as String in (reader as? CogPropertiesReader.Type)?.mimeTypes() ?? [] {
				addClass(className, to: propertiesReadersByMimeTypeDict, forKey: mimeType.lowercased())
			}
		}
	}

	@objc public func setupSource(_ className: String) {
		guard let source = NSClassFromString(className) else { return }
		if source.responds(to: Selector(("schemes"))) {
			for case let scheme as String in (source as? CogSource.Type)?.schemes() ?? [] {
				sourcesDict[scheme] = className
			}
		}
	}

	@objc public func printPluginInfo() {
		// Thousands of entries take seconds to log: off the launch path, from
		// copies, as the registry is complete by now.
		let sources = sourcesDict.copy()
		let containers = containersDict.copy()
		let metadataReaders = metadataReadersDict.copy()
		let metadataWriters = metadataWritersDict.copy()
		let propertiesReadersByExtension = propertiesReadersByExtensionDict.copy()
		let propertiesReadersByMimeType = propertiesReadersByMimeTypeDict.copy()
		let decodersByExtension = decodersByExtensionDict.copy()
		let decodersByMimeType = decodersByMimeTypeDict.copy()
		DispatchQueue.global(qos: .utility).async {
			NSLog("Sources: \(sources)")
			NSLog("Containers: \(containers)")
			NSLog("Metadata Readers: \(metadataReaders)")
			NSLog("Metadata Writers: \(metadataWriters)")
			NSLog("Properties Readers By Extension: \(propertiesReadersByExtension)")
			NSLog("Properties Readers By Mime Type: \(propertiesReadersByMimeType)")
			NSLog("Decoders by Extension: \(decodersByExtension)")
			NSLog("Decoders by Mime Type: \(decodersByMimeType)")
		}
	}

	// MARK: - Sources / containers / decoders

	@objc(audioSourceForURL:)
	public func audioSource(for url: URL) -> CogSource? {
		let scheme = url.scheme ?? ""
		guard let className = sourcesDict[scheme] as? String, let source = NSClassFromString(className) as? NSObject.Type else {
			return nil
		}
		return source.init() as? CogSource
	}

	@objc(urlsForContainerURL:)
	public func urls(forContainerURL url: URL) -> [Any]? {
		let url = CogNormalizeURL(url) ?? url
		let ext = url.pathExtension.lowercased()
		guard let containerSet = containersDict[ext] as? [String] else { return nil }
		if containerSet.count > 1 {
			return CogContainerMulti.urls(forContainerURL: url, containers: containerSet)
		}
		guard let container = NSClassFromString(containerSet[0]) as? CogContainer.Type else { return nil }
		return container.urls(forContainerURL: url)
	}

	// Whether what `container` reads of its tracks is what reading each would
	// give: for `ext`, the decoder and readers picked first all come from the
	// container's own plugin.
	private func priorityOfClass(_ cls: AnyClass) -> Float {
		if let d = cls as? CogDecoder.Type { return d.priority() }
		if let r = cls as? CogMetadataReader.Type { return r.priority() }
		if let p = cls as? CogPropertiesReader.Type { return p.priority() }
		return 0
	}

	private func containerReadsAsReaders(_ container: AnyClass, forExtension ext: String) -> Bool {
		let bundle = Bundle(for: container)
		func ownsFirst(_ classStrings: [String]?) -> Bool {
			guard let classStrings else { return true }
			var top: Float = -.infinity
			for classString in classStrings {
				if let cls = NSClassFromString(classString) {
					top = max(top, priorityOfClass(cls))
				}
			}
			for classString in classStrings {
				if let cls = NSClassFromString(classString) {
					if priorityOfClass(cls) == top && Bundle(for: cls) != bundle { return false }
				}
			}
			return true
		}
		let ext = ext.lowercased()
		return ownsFirst(decodersByExtensionDict[ext] as? [String]) &&
			ownsFirst(metadataReadersDict[ext] as? [String]) &&
			ownsFirst(propertiesReadersByExtensionDict[ext] as? [String])
	}

	@objc(urlsForContainerURL:trackInfo:)
	public func urls(forContainerURL url: URL, trackInfo info: AutoreleasingUnsafeMutablePointer<NSDictionary?>?) -> [Any]? {
		let url = CogNormalizeURL(url) ?? url
		info?.pointee = nil

		let ext = url.pathExtension.lowercased()
		guard let containerSet = containersDict[ext] as? [String] else { return nil }

		// What `container` read that reading each track would read alike.
		func readable(_ container: AnyClass, _ trackInfo: [AnyHashable: Any]) -> [AnyHashable: Any] {
			var result: [AnyHashable: Any] = [:]
			var owned: [String: Bool] = [:]
			for case let trackURL as URL in trackInfo.keys {
				let trackExt = trackURL.pathExtension
				let owns: Bool
				if let o = owned[trackExt] {
					owns = o
				} else {
					owns = containerReadsAsReaders(container, forExtension: trackExt)
					owned[trackExt] = owns
				}
				if owns { result[trackURL] = trackInfo[trackURL] }
			}
			return result
		}

		var trackInfo: [AnyHashable: Any]?
		var urls: [Any]?
		var fileInfo: [AnyHashable: Any]?
		for classString in sortClassesByPriority(containerSet as NSArray) as? [String] ?? [] {
			guard let container = NSClassFromString(classString) else { continue }
			var read: [AnyHashable: Any]?
			if info != nil, let containerClass = container as? NSObject.Type, containerClass.responds(to: Selector(("urlsForContainerURL:trackInfo:"))) {
				var readDict: NSDictionary?
				urls = (container as? CogContainer.Type)?.urls?(forContainerURL: url, trackInfo: &readDict)
				read = readDict as? [AnyHashable: Any]
			} else if let containerProto = container as? CogContainer.Type {
				urls = containerProto.urls(forContainerURL: url)
			}
			let readDict = read ?? [:]
			if fileInfo == nil && (urls?.isEmpty ?? true), let fileEntry = readDict[url] {
				fileInfo = [url: fileEntry]
			}
			var filtered = readDict
			if !readDict.isEmpty { filtered = readable(container, readDict) }
			if fileInfo == nil, let fileEntry = filtered[url] {
				fileInfo = [url: fileEntry]
			}
			if let urls, !urls.isEmpty {
				trackInfo = filtered
				break
			}
		}
		if let fileInfo, trackInfo?[url] == nil, ((urls?.isEmpty ?? true) || (urls as? [URL]) == [url]) {
			trackInfo = fileInfo
		}

		if let info, let trackInfo, !trackInfo.isEmpty {
			// The cover beside the file, as metadataForURL: finds it for tracks
			// that have none of their own.
			var folderArt: Data?
			var lookedForArt = false
			var completed: [AnyHashable: Any] = [:]
			for case let trackURL as URL in trackInfo.keys {
				var entryInfo = trackInfo[trackURL] as? [AnyHashable: Any] ?? [:]
				if (entryInfo["albumArt"] as? Data)?.isEmpty ?? true, url.isFileURL {
					if !lookedForArt {
						folderArt = PluginCache.shared.folderCoverArt((url.path as NSString).deletingLastPathComponent)
						lookedForArt = true
					}
					if let folderArt {
						entryInfo["albumArt"] = folderArt
					}
				}
				completed[trackURL] = entryInfo
			}
			info.pointee = completed as NSDictionary
		}

		return urls
	}

	@objc(dependencyUrlsForContainerURL:)
	public func dependencyUrls(forContainerURL url: URL) -> [Any]? {
		let url = CogNormalizeURL(url) ?? url
		let ext = url.pathExtension.lowercased()
		guard let containerSet = containersDict[ext] as? [String] else { return nil }
		if containerSet.count > 1 {
			return CogContainerMulti.dependencyUrls(forContainerURL: url, containers: containerSet)
		}
		guard let container = NSClassFromString(containerSet[0]) else { return nil }
		if container.responds(to: Selector(("dependencyUrlsForContainerURL:"))) {
			return (container as? CogContainer.Type)?.dependencyUrls?(forContainerURL: url)
		}
		return nil
	}

	// Note: Source is assumed to already be opened.
	@objc(audioDecoderForSource:skipCue:)
	public func audioDecoder(for source: CogSource, skipCue skip: Bool) -> CogDecoder? {
		let ext = (source.url()?.pathExtension ?? "").lowercased()
		var classString: String?
		if let decoders = decodersByExtensionDict[ext] as? [String] {
			if decoders.count > 1 {
				if skip {
					let filtered = decoders.filter { $0 != "CueSheetDecoder" }
					return CogDecoderMulti(decoders: filtered)
				}
				return CogDecoderMulti(decoders: decoders)
			} else {
				classString = decoders[0]
			}
		} else if let decoders = decodersByMimeTypeDict[(source.mimeType() ?? "").lowercased()] as? [String] {
			if decoders.count > 1 {
				return CogDecoderMulti(decoders: decoders)
			} else {
				classString = decoders[0]
			}
		} else {
			classString = "SilenceDecoder"
		}

		if skip && classString == "CueSheetDecoder" {
			classString = "SilenceDecoder"
		}

		guard let classString, let decoder = NSClassFromString(classString) as? NSObject.Type else { return nil }
		return decoder.init() as? CogDecoder
	}

	// MARK: - Cover files

	@objc(isCoverFile:)
	public class func isCoverFile(_ fileName: String) -> Bool {
		let base = ((fileName as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
		for coverFileName in coverNames() {
			if base.hasSuffix(coverFileName) {
				return true
			}
		}
		return false
	}

	@objc public class func coverNames() -> [String] {
		return ["cover", "folder", "album", "front"]
	}

	// MARK: - Metadata / properties

	@objc(metadataForURL:skipCue:)
	public func metadata(for url: URL, skipCue skip: Bool) -> [AnyHashable: Any]? {
		let url = CogNormalizeURL(url) ?? url

		let urlScheme = url.scheme ?? ""
		if urlScheme == "http" || urlScheme == "https" { return nil }

		if let cacheData = PluginCache.shared.accessMetadata(url, skipCue: skip) {
			return cacheData
		}

		var cacheData: [AnyHashable: Any]?
		repeat {
			let ext = url.pathExtension.lowercased()
			if let readers = metadataReadersDict[ext] as? [String] {
				if readers.count > 1 {
					if skip {
						let filtered = readers.filter { $0 != "CueSheetMetadataReader" }
						cacheData = CogMetadataReaderMulti.metadata(forURL: url, readers: filtered)
						break
					}
					cacheData = CogMetadataReaderMulti.metadata(forURL: url, readers: readers)
					break
				} else {
					let classString = readers[0]
					if skip && classString == "CueSheetMetadataReader" {
						cacheData = nil
						break
					}
					if let reader = NSClassFromString(classString) as? CogMetadataReader.Type {
						cacheData = reader.metadata(for: url)
					}
				}
			} else {
				cacheData = nil
				break
			}
		} while false

		var result = cacheData ?? [:]

		if (result["albumArt"] as? Data) == nil {
			// Try to load image from external file
			if let image = PluginCache.shared.folderCoverArt((url.path as NSString).deletingLastPathComponent) {
				result["albumArt"] = image
			}
		}

		PluginCache.shared.insertMetadata(url, skipCue: skip, metadata: result)
		return result
	}

	// If no properties reader is defined, use the decoder's properties.
	@objc(propertiesForURL:skipCue:)
	public func properties(for url: URL, skipCue skip: Bool) -> [AnyHashable: Any]? {
		let url = CogNormalizeURL(url) ?? url

		let urlScheme = url.scheme ?? ""
		if urlScheme == "http" || urlScheme == "https" { return nil }

		if let properties = PluginCache.shared.accessProperties(url, skipCue: skip) {
			return properties
		}

		let ext = url.pathExtension.lowercased()

		guard let source = audioSource(for: url), source.open(url) else { return nil }

		var classString: String?
		if let readers = propertiesReadersByExtensionDict[ext] as? [String] {
			if readers.count > 1 {
				let properties = CogPropertiesReaderMulti.properties(forSource: source, readers: readers)
				if !properties.isEmpty {
					PluginCache.shared.insertProperties(url, skipCue: skip, properties: properties)
					return properties
				}
			} else {
				classString = readers[0]
			}
		} else if let readers = propertiesReadersByMimeTypeDict[(source.mimeType() ?? "").lowercased()] as? [String] {
			if readers.count > 1 {
				let properties = CogPropertiesReaderMulti.properties(forSource: source, readers: readers)
				if !properties.isEmpty {
					PluginCache.shared.insertProperties(url, skipCue: skip, properties: properties)
					return properties
				}
			} else {
				classString = readers[0]
			}
		}

		if let classString, let reader = NSClassFromString(classString) as? CogPropertiesReader.Type {
			if let properties = reader.properties(for: source), !properties.isEmpty {
				PluginCache.shared.insertProperties(url, skipCue: skip, properties: properties)
				return properties
			}
		}

		guard let decoder = audioDecoder(for: source, skipCue: skip), decoder.open(source) else { return nil }
		let properties = decoder.properties() ?? [:]
		let metadata = decoder.metadata() ?? [:]
		decoder.close()

		let cacheData = (NSDictionary(byMerging: properties, with: metadata) as? [AnyHashable: Any]) ?? [:]
		PluginCache.shared.insertProperties(url, skipCue: skip, properties: cacheData)
		return cacheData
	}

	// MARK: - Tag writing

	// The writer that will save the file, with what its probe answered.
	private func metadataWriter(for url: URL, capabilities: AutoreleasingUnsafeMutablePointer<NSDictionary?>?) -> AnyClass? {
		capabilities?.pointee = [:]
		if url.fragment != nil { return nil }
		let ext = url.pathExtension.lowercased()
		guard let writers = metadataWritersDict[ext] as? [String], !writers.isEmpty else { return nil }
		for className in sortClassesByPriority(writers as NSArray) as? [String] ?? [] {
			guard let writer = NSClassFromString(className) as? CogMetadataWriter.Type else { continue }
			let probed = writer.capabilities(for: url) ?? [:]
			if (probed[CogTagWriterWritable] as? NSNumber)?.boolValue == true {
				capabilities?.pointee = probed as NSDictionary
				return writer
			}
		}
		return nil
	}

	@objc(tagWritingCapabilitiesForURL:)
	public func tagWritingCapabilities(for url: URL) -> [AnyHashable: Any]? {
		var capabilities: NSDictionary?
		_ = metadataWriter(for: url, capabilities: &capabilities)
		return capabilities as? [AnyHashable: Any]
	}

	@objc(writableTagsForURL:)
	public func writableTags(for url: URL) -> [AnyHashable: Any]? {
		guard let writer = metadataWriter(for: url, capabilities: nil) as? CogMetadataWriter.Type else { return nil }
		return writer.tags(for: url)
	}

	@objc(writeTags:toURL:replace:error:)
	public func writeTags(_ tags: [AnyHashable: Any], to url: URL, replace: Bool) throws {
		guard let writer = metadataWriter(for: url, capabilities: nil) as? CogMetadataWriter.Type else {
			throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnsupportedSchemeError, userInfo: [NSURLErrorKey: url])
		}
		// Even a failed save may have changed the file.
		defer { forgetMetadata(for: url) }
		try writer.writeTags(tags, to: url, replace: replace)
	}

	@objc(forgetMetadataForURL:)
	public func forgetMetadata(for url: URL) {
		// Keyed as metadataForURL: keys it.
		if let url = CogNormalizeURL(url) {
			PluginCache.shared.forget(url)
		}
	}
}
