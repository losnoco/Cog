//
//  Telemetry.swift
//  Cog
//
//  Sentry setup, the events the app reports, and the privacy rules applied to
//  everything Sentry sends.
//

import CoreData
import Foundation
@preconcurrency import Sentry

/// What Cog sends to Sentry, once the user has consented: crash and error
/// reports, performance traces with their profiles, logs and metrics.
///
/// Privacy rules, enforced here for every kind of data:
/// - No default PII: no IP address, no device or user name.
/// - Paths and URLs are reduced before anything leaves the machine. A local
///   file, or any non-HTTP URL, keeps only its extension. An HTTP URL keeps
///   only its scheme and host; its path, query, fragment and credentials go.
/// - Failed HTTP requests aren't reported: the URLs are the user's streams and
///   services, and their failures aren't Cog's.
/// - No trace headers are added to outgoing requests, so radio stations and
///   web services never see Sentry's trace IDs.
/// - No HTTP headers, cookies or bodies are attached.
enum Telemetry {
	private static let dsn = "https://8d513c80b8d4859ee7681f30c1afba67@o4511625069658112.ingest.us.sentry.io/4512494178861056"

	/// Share of transactions that are traced, and profiled with them.
	private static let tracesSampleRate = 0.2

	static func start() {
		SentrySDK.start { options in
			options.dsn = dsn
#if DEBUG
			options.debug = true
#endif
			options.sendDefaultPii = false
			options.enableAppHangTracking = false
			options.enableMetricKit = true
			// A hang's samples go as a flame graph, each branch with its share
			// of the time, not flattened into one made-up stack.
			options.experimental.metrickit.hangReportingMode = .flamegraphAttachment

			// Tracing and profiling
			options.tracesSampleRate = NSNumber(value: tracesSampleRate)
			options.tracePropagationTargets = []
			options.configureProfiling = { profiling in
				profiling.sessionSampleRate = 1.0
				profiling.lifecycle = .trace
			}

			// Network: spans and breadcrumbs only, with their URLs reduced.
			options.enableCaptureFailedRequests = false

			// Logs and metrics
			options.enableLogs = true
			options.enableMetrics = true

			options.beforeSend = { event in
				TelemetryScrubber.scrub(event)
				return event
			}
			options.beforeSendSpan = { span in
				TelemetryScrubber.scrub(span)
				return span
			}
			options.beforeBreadcrumb = { crumb in
				TelemetryScrubber.scrub(crumb)
				return crumb
			}
			options.beforeSendLog = { log in
				TelemetryScrubber.scrub(log)
				return log
			}
			options.beforeSendMetric = { metric in
				var metric = metric
				metric.attributes = metric.attributes.mapValues { value in
					if case let .string(s) = value {
						return .string(TelemetryScrubber.scrub(s))
					}
					return value
				}
				return metric
			}

			options.onLastRunStatusDetermined = { status, event in
				guard status == .didCrash, let event else { return }
				nonisolated(unsafe) let eventId = event.eventId
				Task { @MainActor in
					let fbcon = FeedbackController()
					fbcon.completionHandler = { sent in
						if sent {
							let feedback = SentryFeedback(message: fbcon.comments ?? "", name: fbcon.name ?? "", email: fbcon.email ?? "", source: .custom, associatedEventId: eventId, attachments: nil)
							SentrySDK.capture(feedback: feedback)
						}
					}
					fbcon.showWindow(nil)
				}
			}
		}
	}

	static func stop() {
		if SentrySDK.isEnabled {
			SentrySDK.close()
		}
	}

	// MARK: - Playback

	/// A track began playing.
	static func trackStarted(_ pe: PlaylistEntry) {
		guard SentrySDK.isEnabled else { return }
		SentrySDK.metrics.count("playback.track_started", value: 1, options: SentryMetricOptions(attributes: attributes(of: pe)))
	}

	/// A track couldn't be opened or decoded.
	static func trackFailed(_ pe: PlaylistEntry) {
		guard SentrySDK.isEnabled else { return }
		let attributes = attributes(of: pe)
		SentrySDK.metrics.count("playback.track_failed", value: 1, options: SentryMetricOptions(attributes: attributes))
		SentrySDK.logger.warn("Track failed to play", attributes: attributes)
	}

	/// The format of a track, without anything that identifies it.
	private static func attributes(of pe: PlaylistEntry) -> [String: String] {
		var attributes: [String: String] = [:]
		if let url = pe.url {
			attributes["url.scheme"] = url.scheme ?? ""
			let ext = url.pathExtension.lowercased()
			if !ext.isEmpty, ext.count <= 8 {
				attributes["file.extension"] = ext
			}
		}
		if let codec = pe.codec, !codec.isEmpty {
			attributes["codec"] = codec
		}
		return attributes
	}
}

/// Removes paths and URLs from what Sentry sends. See ``Telemetry``.
enum TelemetryScrubber {
	/// Any URL, with or without percent-encoding.
	private static let urlPattern = try! NSRegularExpression(pattern: #"\b([A-Za-z][A-Za-z0-9+.\-]*)://([^\s'"<>]*)"#)

	/// An absolute path in user space. A path may contain spaces, so a match
	/// first runs up to the nearest extension followed by a delimiter, and
	/// otherwise up to the next whitespace.
	private static let pathPattern = try! NSRegularExpression(
		pattern: #"(?<![\w.:/~])(?:~|/(?:Users|Volumes|private|var|tmp|Library|Network|Applications))/(?:[^\n'"<>]*?\.[A-Za-z0-9]{1,8}(?=$|[\s'"<>),;\]])|[^\s'"<>]*)"#)

	/// URL schemes whose host may be kept.
	private static let networkSchemes: Set<String> = ["http", "https", "icy", "ws", "wss"]

	/// The span and breadcrumb data keys that hold a URL's query or fragment.
	private static let droppedDataKeys: Set<String> = ["http.query", "http.fragment"]

	static func scrub(_ string: String) -> String {
		if !string.contains("/") { return string }
		let urlsDone = replace(urlPattern, in: string) { match, ns in
			let scheme = ns.substring(with: match.range(at: 1)).lowercased()
			let rest = ns.substring(with: match.range(at: 2))
			return reducedURL(scheme: scheme, rest: rest)
		}
		return replace(pathPattern, in: urlsDone) { match, ns in
			"<path>" + extensionSuffix(ns.substring(with: match.range))
		}
	}

	private static func reducedURL(scheme: String, rest: String) -> String {
		if networkSchemes.contains(scheme) {
			var authority = rest.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
			if let at = authority.lastIndex(of: "@") {
				authority = authority[authority.index(after: at)...]
			}
			let hasMore = rest.count > authority.count
			return "\(scheme)://\(authority)" + (hasMore ? "/<path>" : "")
		}
		let path = String(rest.prefix { $0 != "?" && $0 != "#" })
		return "\(scheme)://<path>" + extensionSuffix(path)
	}

	/// ".ext" when a path ends in a plausible extension, else "".
	private static func extensionSuffix(_ path: String) -> String {
		let ext = (path as NSString).pathExtension
		guard !ext.isEmpty, ext.count <= 8, ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return "" }
		return "." + ext.lowercased()
	}

	private static func replace(_ regex: NSRegularExpression, in string: String, with transform: (NSTextCheckingResult, NSString) -> String) -> String {
		let ns = string as NSString
		let matches = regex.matches(in: string, range: NSRange(location: 0, length: ns.length))
		if matches.isEmpty { return string }
		let out = NSMutableString(string: string)
		for match in matches.reversed() {
			out.replaceCharacters(in: match.range, with: transform(match, ns))
		}
		return out as String
	}

	static func scrub(_ value: Any) -> Any {
		switch value {
		case let s as String:
			return scrub(s)
		case let array as [Any]:
			return array.map { scrub($0) }
		case let dict as [String: Any]:
			return scrub(dict)
		default:
			return value
		}
	}

	static func scrub(_ dict: [String: Any]) -> [String: Any] {
		var out: [String: Any] = [:]
		for (key, value) in dict where !droppedDataKeys.contains(key) {
			out[key] = scrub(value)
		}
		return out
	}

	// MARK: - Sentry types

	static func scrub(_ event: Event) {
		if let message = event.message {
			event.message = SentryMessage(formatted: scrub(message.formatted))
		}
		if let exceptions = event.exceptions {
			for exception in exceptions {
				if let value = exception.value {
					exception.value = scrub(value)
				}
			}
		}
		if let request = event.request {
			if let url = request.url {
				request.url = scrub(url)
			}
			request.queryString = nil
			request.fragment = nil
			request.headers = nil
			request.cookies = nil
		}
		event.breadcrumbs?.forEach { scrub($0) }
		if let tags = event.tags {
			event.tags = tags.mapValues { scrub($0) }
		}
		if let extra = event.extra {
			event.extra = scrub(extra)
		}
		if let context = event.context {
			event.context = context.mapValues { scrub($0) }
		}
		if let transaction = event.transaction {
			event.transaction = scrub(transaction)
		}
	}

	static func scrub(_ span: Span) {
		if let description = span.spanDescription {
			span.spanDescription = scrub(description)
		}
		for (key, value) in span.data {
			if droppedDataKeys.contains(key) {
				span.removeData(key: key)
			} else if value is String || value is [Any] || value is [String: Any] {
				span.setData(value: scrub(value), key: key)
			}
		}
	}

	static func scrub(_ crumb: Breadcrumb) {
		if let message = crumb.message {
			crumb.message = scrub(message)
		}
		for (key, value) in crumb.data ?? [:] {
			if droppedDataKeys.contains(key) {
				crumb.setData(value: nil, key: key)
			} else if value is String || value is [Any] || value is [String: Any] {
				crumb.setData(value: scrub(value), key: key)
			}
		}
	}

	static func scrub(_ log: SentryLog) {
		log.body = scrub(log.body)
		for (key, attribute) in log.attributes {
			if attribute.type == "string", let s = attribute.value as? String {
				let scrubbed = scrub(s)
				if scrubbed != s {
					log.setAttribute(SentryLog.Attribute(string: scrubbed), forKey: key)
				}
			}
		}
	}
}

// MARK: - Playlist storage

/// Reports a playlist save that Core Data refused by raising an exception.
///
/// Only entity names, attribute names and version numbers are sent, never the
/// values: those are the user's file names, titles and paths.
@objcMembers
final class PlaylistSaveTelemetry: NSObject {
	/// One line per conflict, without any attribute values.
	static func conflictSummary(for userInfo: [AnyHashable: Any]?) -> String {
		conflicts(in: userInfo).map { conflict in
			conflict.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " ")
		}.joined(separator: "\n")
	}

	static func reportSaveException(_ exception: NSException) {
		guard SentrySDK.isEnabled else { return }
		let conflicts = conflicts(in: exception.userInfo)
		let event = Event(level: .error)
		event.message = SentryMessage(formatted: "Playlist save raised \(exception.name.rawValue)")
		event.fingerprint = ["playlist-save-exception", exception.name.rawValue]
		event.tags = ["playlist.save": "exception"]
		event.extra = [
			"exception.name": exception.name.rawValue,
			"conflict.count": conflicts.count,
			"conflicts": conflicts,
		]
		SentrySDK.capture(event: event)
	}

	private static func conflicts(in userInfo: [AnyHashable: Any]?) -> [[String: String]] {
		guard let list = userInfo?["conflictList"] as? [Any] else { return [] }
		return list.map { item -> [String: String] in
			if let conflict = item as? NSMergeConflict {
				return describe(conflict)
			}
			if let conflict = item as? NSConstraintConflict {
				return [
					"kind": "constraint",
					"entity": conflict.databaseObject?.entity.name ?? conflict.conflictingObjects.first?.entity.name ?? "?",
					"constraint": conflict.constraint.sorted().joined(separator: ","),
					"objects": String(conflict.conflictingObjects.count),
				]
			}
			return ["kind": String(describing: type(of: item))]
		}
	}

	private static func describe(_ conflict: NSMergeConflict) -> [String: String] {
		let object = conflict.sourceObject
		var out: [String: String] = [
			"kind": "merge",
			"entity": object.entity.name ?? "?",
			"oldVersion": String(conflict.oldVersionNumber),
			"newVersion": String(conflict.newVersionNumber),
			// A missing persisted snapshot means the row is gone from the store.
			"deletedInStore": String(conflict.persistedSnapshot == nil),
			"deletedInContext": String(object.isDeleted),
			"inserted": String(object.isInserted),
			"changedKeys": object.changedValues().keys.sorted().joined(separator: ","),
		]
		if let persisted = conflict.persistedSnapshot, let cached = conflict.cachedSnapshot ?? conflict.objectSnapshot {
			let keys = Set(persisted.keys).union(cached.keys)
			let differing = keys.filter { key in
				!((persisted[key] as? NSObject)?.isEqual(cached[key]) ?? (cached[key] == nil))
			}
			out["storeChangedKeys"] = differing.sorted().joined(separator: ",")
		}
		return out
	}
}
