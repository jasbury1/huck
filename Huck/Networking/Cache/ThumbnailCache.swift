//
//  ThumbnailCache.swift
//  Huck
//
//  Created by James Asbury on 8/2/26.
//

import ImageIO
import UIKit

/// A thread-safe, in-memory cache of story thumbnail images, keyed by page URL.
///
/// Story cells need a small preview image for the linked page. Rather than using
/// `LPMetadataProvider` — which spins up a headless WebKit process per URL and
/// downloads the whole page plus its subresources — we fetch the page's
/// Open Graph image directly with a plain request, falling back to the
/// site's favicon. This is dramatically cheaper and keeps the console free of
/// WebContent-process and cancellation noise.
///
/// Being an `actor` isolates its mutable state so the many story cells fetching
/// at once can never race on the underlying storage. It mirrors `StoryCache`:
///  - **Request coalescing:** concurrent requests for the same URL share a
///    single network fetch (tracked in `inFlight`).
///  - **Bounded concurrency:** at most `maxConcurrentFetches` network fetches
///    run at once (via `gate`). This matters because a paged `TabView`
///    (e.g. the profile screen) realises its whole list at once, so every cell
///    would otherwise fire a fetch simultaneously and flood the network.
///  - **Off-main downsampling:** fetched images are decoded and shrunk to the
///    thumbnail's pixel size *here*, off the main thread, so SwiftUI never
///    decodes a full-size image at draw time (which was freezing the UI).
///  - **Detached fetches:** the work runs in an unstructured `Task`, so a cell
///    scrolling off-screen (which cancels its `.task`) does not cancel or waste
///    the fetch — it completes and is cached for the next appearance.
///  - **LRU eviction:** the cache is bounded to `capacity` entries; the least
///    recently used image is dropped when it overflows.
actor ThumbnailCache {
    /// Completed thumbnail images (already downsampled and decoded).
    private var entries: [URL: UIImage] = [:]
    /// Recency order for `entries`; most-recently-used URL is last.
    private var lru: [URL] = []
    /// In-progress fetches, so concurrent requests for one URL are coalesced.
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]

    /// Maximum number of completed entries to retain.
    private let capacity = 200

    /// When each page last failed to give a thumbnail. A page that has none,
    /// or won't load — plain HTTP, a broken certificate, a PDF — fails the
    /// same way every time, and without this it was asked again by every row
    /// whose look-ahead covered it: one PDF was fetched 14 times in 3 seconds.
    private var failures: [URL: Date] = [:]

    /// How long a failure stands before the page is tried again — long enough
    /// to stop the repeats, short enough that a page that failed only for a
    /// dropped connection gets its thumbnail on a later visit.
    private let failureRetryInterval: TimeInterval = 5 * 60

    private let transport: any HTTPTransport

    init(transport: any HTTPTransport) {
        self.transport = transport
    }

    /// Returns a thumbnail for the given page, fetching it if necessary.
    /// Concurrent calls for the same URL share one network request.
    func thumbnail(for pageURL: URL) async -> UIImage? {
        // Cache hit.
        if let image = entries[pageURL] {
            touch(pageURL)
            return image
        }
        // A fetch for this URL is already running — await its result.
        if let existing = inFlight[pageURL] {
            return await existing.value
        }
        // Failed recently: it will again.
        if hasFailedRecently(pageURL) {
            return nil
        }
        // Cache miss: start a fetch and record it *before* suspending, so that
        // any request arriving during the await coalesces onto this same task.
        let task = Task { [transport] in await Self.fetchThumbnail(for: pageURL, via: transport) }
        inFlight[pageURL] = task
        let image = await task.value
        inFlight[pageURL] = nil

        if let image {
            insert(image, for: pageURL)
        } else {
            recordFailure(pageURL)
        }
        return image
    }

    /// Warms the cache for the given page URLs ahead of display without blocking
    /// the caller. Each URL flows through the same coalescing and gated path as
    /// `thumbnail(for:)`, so this never exceeds the concurrency cap nor duplicates
    /// a fetch already cached or in flight. Because the gate is LIFO, this
    /// prefetch work yields to any thumbnail a visible cell requests afterward.
    func prefetch(urls: [URL]) {
        for url in urls where entries[url] == nil && inFlight[url] == nil && !hasFailedRecently(url) {
            Task { _ = await self.thumbnail(for: url) }
        }
    }

    private func hasFailedRecently(_ url: URL) -> Bool {
        guard let failedAt = failures[url] else { return false }
        return Date.now.timeIntervalSince(failedAt) < failureRetryInterval
    }

    private func recordFailure(_ url: URL) {
        failures[url] = .now
        // Bounded like the images: past twice their number, drop the ones
        // that have stood their time.
        if failures.count > capacity * 2 {
            failures = failures.filter { Date.now.timeIntervalSince($0.value) < failureRetryInterval }
        }
    }

    // MARK: - Fetching

    /// Caps how many fetches touch the network at once, so realising a whole
    /// list of cells simultaneously doesn't launch dozens of parallel requests.
    private static let gate = AsyncSemaphore(value: 6)

    /// The thumbnail's side in pixels: the largest cell square at 3x. Images
    /// are downsampled so their *shorter* side is this, since the square crops
    /// the longer one, and we never hold or decode a full-resolution asset.
    private static let thumbnailPixelSize = ThumbnailSize.largestSide * 3

    /// A desktop-ish User-Agent; some sites omit Open Graph tags otherwise.
    private static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    private static func fetchThumbnail(for pageURL: URL, via transport: any HTTPTransport) async -> UIImage? {
        await gate.wait()
        let image = await loadThumbnail(for: pageURL, via: transport)
        await gate.signal()
        return image
    }

    private static func loadThumbnail(for pageURL: URL, via transport: any HTTPTransport) async -> UIImage? {
        // 1. Prefer the page's Open Graph / Twitter card image.
        if let imageURL = await openGraphImageURL(for: pageURL, via: transport),
           let image = await downloadImage(from: imageURL, endpoint: "Open Graph image", via: transport) {
            return image
        }
        // 2. Fall back to the site's favicon.
        if let faviconURL = faviconURL(for: pageURL),
           let image = await downloadImage(from: faviconURL, endpoint: "Favicon", via: transport) {
            return image
        }
        return nil
    }

    /// Downloads the page HTML and extracts the `og:image` (or Twitter card)
    /// URL, resolved against the page URL.
    private static func openGraphImageURL(for pageURL: URL, via transport: any HTTPTransport) async -> URL? {
        var request = URLRequest(url: pageURL)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html", forHTTPHeaderField: "Accept")

        guard let (data, response) = try? await transport.data(for: request, kind: .thumbnail, endpoint: "Article page"),
              (200..<300).contains(response.statusCode) else {
            return nil
        }

        // The tags we need live in <head>; decode a bounded prefix so we don't
        // stringify multi-megabyte pages.
        let prefix = data.prefix(256_000)
        guard let html = String(data: prefix, encoding: .utf8)
            ?? String(data: prefix, encoding: .isoLatin1),
            let content = metaContent(
                in: html,
                for: [
                    "og:image",
                    "og:image:url",
                    "og:image:secure_url",
                    "twitter:image",
                    "twitter:image:src",
                ]
            ) else {
            return nil
        }

        // Content is a URL that may be relative or protocol-relative, and may
        // carry HTML-escaped ampersands.
        let unescaped = content.replacingOccurrences(of: "&amp;", with: "&")
        return URL(string: unescaped, relativeTo: pageURL)?.absoluteURL
    }

    private static func faviconURL(for pageURL: URL) -> URL? {
        guard let host = pageURL.host else { return nil }
        // Google's favicon service returns a reasonably sized, reliable icon
        // with its own fallbacks — ideal for a small feed thumbnail.
        return URL(string: "https://www.google.com/s2/favicons?sz=128&domain=\(host)")
    }

    /// `endpoint` names the kind of image for the debug screen's request counts.
    private static func downloadImage(from url: URL, endpoint: String, via transport: any HTTPTransport) async -> UIImage? {
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await transport.data(for: request, kind: .thumbnail, endpoint: endpoint),
              (200..<300).contains(response.statusCode) else {
            return nil
        }
        // Downsample + decode here, off the main thread.
        return downsampledImage(from: data)
    }

    /// Decodes `data` into a thumbnail-sized, fully-decoded `UIImage` using
    /// ImageIO. Downsampling keeps memory tiny and, crucially,
    /// `kCGImageSourceShouldCacheImmediately` forces the decode to happen now
    /// (on this background executor) rather than lazily on the main thread when
    /// SwiftUI draws the image.
    private static func downsampledImage(from data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        // ImageIO caps the longer side, so scale the cap by the aspect ratio to
        // land the shorter side on the square's size. A wide Open Graph image
        // would otherwise come out too short and be stretched up, blurry. The
        // ratio is capped so a long banner can't balloon the decoded size.
        var maxPixelSize = thumbnailPixelSize
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
           let height = properties[kCGImagePropertyPixelHeight] as? CGFloat,
           min(width, height) > 0 {
            maxPixelSize *= min(max(width, height) / min(width, height), 2.5)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxPixelSize.rounded(.up)),
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }

    // MARK: - HTML parsing

    /// Returns the `content` value of the first `<meta>` tag whose `property`
    /// or `name` attribute matches one of `keys` (case-insensitive).
    private static func metaContent(in html: String, for keys: [String]) -> String? {
        let wanted = Set(keys.map { $0.lowercased() })
        let metaPattern = "<meta\\b[^>]*>"
        guard let metaRegex = try? NSRegularExpression(
            pattern: metaPattern,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else { return nil }

        let range = NSRange(html.startIndex..., in: html)
        for match in metaRegex.matches(in: html, range: range) {
            guard let tagRange = Range(match.range, in: html) else { continue }
            let tag = String(html[tagRange])

            guard let key = attribute("property", in: tag) ?? attribute("name", in: tag),
                  wanted.contains(key.lowercased()) else { continue }

            if let content = attribute("content", in: tag), !content.isEmpty {
                return content
            }
        }
        return nil
    }

    /// Extracts a single-, double-, or unquoted HTML attribute value from a tag.
    private static func attribute(_ name: String, in tag: String) -> String? {
        let pattern = "\\b\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
            return nil
        }
        let range = NSRange(tag.startIndex..., in: tag)
        guard let match = regex.firstMatch(in: tag, range: range) else { return nil }

        for group in 1...3 {
            if let valueRange = Range(match.range(at: group), in: tag) {
                return String(tag[valueRange])
            }
        }
        return nil
    }

    // MARK: - Storage helpers

    private func insert(_ image: UIImage, for url: URL) {
        entries[url] = image
        touch(url)
        evictIfNeeded()
    }

    /// Marks `url` as most-recently-used.
    private func touch(_ url: URL) {
        if let index = lru.firstIndex(of: url) {
            lru.remove(at: index)
        }
        lru.append(url)
    }

    /// Drops least-recently-used entries until we are within `capacity`.
    private func evictIfNeeded() {
        while entries.count > capacity, let oldest = lru.first {
            lru.removeFirst()
            entries[oldest] = nil
        }
    }
}
