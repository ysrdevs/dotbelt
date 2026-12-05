import AppKit
import PDFKit
import WebKit

/// Turns a web page into a PDF with real pages. The page is loaded in a web view that is never shown,
/// and once it has loaded it is printed to a file the way a browser prints: on paper of a given size,
/// with margins, as many pages as it needs. Links in the page are links in the PDF. Nothing the page
/// leaves behind is kept: no cookies, no history, no stored files.
enum WebPDF {
    /// What a page may fetch while it loads.
    enum Reach {
        /// Only the files in this folder. Nothing is asked of any network, and the page's own scripts
        /// do not run.
        case folder(URL)
        /// The page and whatever it asks for, as in a browser.
        case web
    }

    struct Request {
        /// A file on this Mac, or a web address.
        var source: URL
        var reach: Reach
        /// The size of the paper, in points.
        var paper: CGSize
        /// The white left on every side, in points.
        var margin: CGFloat
        /// Javascript to run in the page once it has loaded and before it is printed: the body of a
        /// function, which may wait. If it gives back three numbers, they are the width of the paper,
        /// its height and the margin to print with instead.
        var script: String?
        /// How long the page may take to load, in seconds.
        var limit: TimeInterval = 30
    }

    struct Made {
        var pages: Int
        /// What the page calls itself. Empty when it does not say.
        var title: String
    }

    /// A browser prints a page a little smaller than it shows it: four fifths of the size. A page that
    /// wants a pixel to come out as a point enlarges itself by as much (`html { zoom: 1.25 }`).
    static let shrink = 0.8

    /// No more than this many hidden web views work at once, however many files are being converted.
    /// Each is a program of its own that takes memory, and none is quicker for having more beside it.
    private static let seats = DispatchSemaphore(value: 4)

    /// Loads the page and saves it as a PDF at `place`. It may be called from any thread: from the main
    /// thread it keeps the main thread's own work going while it waits, and from another it waits for
    /// the main thread, where web views live. `progress` hears how far along it is, from 0 to 1, on
    /// the main thread. When it fails or is stopped, nothing is left at `place`.
    static func save(
        _ request: Request, to place: URL, progress: @escaping (Double) -> Void = { _ in },
        stopped: () -> Bool = { false }
    ) throws -> Made {
        let printer = Printer(request, place, progress)
        if Thread.isMainThread {
            printer.begin()
            while !printer.isOver {
                if stopped() { printer.stop() }
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
            }
        } else {
            while seats.wait(timeout: .now() + 0.05) == .timedOut {
                if stopped() { throw Stopped() }
            }
            defer { seats.signal() }
            DispatchQueue.main.async { printer.begin() }
            // A main thread that never gets round to it is not waited on for ever.
            let patience = Date().addingTimeInterval(60)
            while printer.over.wait(timeout: .now() + 0.05) == .timedOut {
                if stopped() { DispatchQueue.main.async { printer.stop() } }
                if !printer.hasBegun, Date() > patience {
                    DispatchQueue.main.async { printer.give(up: Problem("The Mac was too busy to make the PDF. Try again.")) }
                }
            }
        }
        return try printer.outcome()
    }

    /// Lets a page have files and nothing else: every request for anything on a network is turned
    /// away before it is sent. Made once and kept. Main thread only.
    private static var fence: WKContentRuleList?
    private static var fenceWaiters: [(WKContentRuleList?) -> Void] = []

    private static func fenced(_ then: @escaping (WKContentRuleList?) -> Void) {
        if let fence { return then(fence) }
        fenceWaiters.append(then)
        guard fenceWaiters.count == 1 else { return }
        // The rules are worked out into a folder, which is removed again once they are in hand.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Dotbelt-rules-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let rules = """
        [{"trigger": {"url-filter": ".*"}, "action": {"type": "block"}},
         {"trigger": {"url-filter": "^file:"}, "action": {"type": "ignore-previous-rules"}},
         {"trigger": {"url-filter": "^data:"}, "action": {"type": "ignore-previous-rules"}},
         {"trigger": {"url-filter": "^blob:"}, "action": {"type": "ignore-previous-rules"}},
         {"trigger": {"url-filter": "^about:"}, "action": {"type": "ignore-previous-rules"}}]
        """
        let store = WKContentRuleListStore(url: folder)
        store?.compileContentRuleList(forIdentifier: "files-only", encodedContentRuleList: rules) { list, _ in
            fence = list
            try? FileManager.default.removeItem(at: folder)
            let waiting = fenceWaiters
            fenceWaiters = []
            for waiter in waiting { waiter(list) }
        }
        if store == nil {
            try? FileManager.default.removeItem(at: folder)
            let waiting = fenceWaiters
            fenceWaiters = []
            for waiter in waiting { waiter(nil) }
        }
    }

    /// One page on its way to becoming a PDF. Everything here but `outcome` happens on the main thread.
    private final class Printer: NSObject, WKNavigationDelegate, WKUIDelegate {
        private let request: Request
        private let place: URL
        private let progress: (Double) -> Void
        let over = DispatchSemaphore(value: 0)

        private let lock = NSLock()
        private var result: Result<Made, Error>?
        private var begun = false

        private var view: WKWebView?
        private var window: NSWindow?
        private var watch: Timer?
        private var loading: NSKeyValueObservation?
        /// When the step in hand has taken too long.
        private var deadline = Date.distantFuture
        private enum Step { case waiting, loading, settling, printing, done }
        private var step = Step.waiting
        private var arrived = false
        /// True when the page was still loading at the time limit, and is printed as far as it got.
        private var late = false
        /// True once a page has been read a second time, as UTF-8.
        private var reread = false
        private var refusal: Problem?
        private var stopping = false
        private var title = ""
        private var paper: CGSize
        private var margin: CGFloat

        init(_ request: Request, _ place: URL, _ progress: @escaping (Double) -> Void) {
            self.request = request
            self.place = place
            self.progress = progress
            paper = request.paper
            margin = request.margin
        }

        var isOver: Bool {
            lock.lock()
            defer { lock.unlock() }
            return result != nil
        }

        var hasBegun: Bool {
            lock.lock()
            defer { lock.unlock() }
            return begun
        }

        func outcome() throws -> Made {
            lock.lock()
            let result = self.result
            lock.unlock()
            guard let result else { throw Problem("The PDF could not be made.") }
            return try result.get()
        }

        private var isFile: Bool {
            if case .folder = request.reach { return true }
            return false
        }

        private var name: String {
            request.source.isFileURL ? request.source.lastPathComponent : (request.source.host ?? "The page")
        }

        // MARK: Loading

        func begin() {
            lock.lock()
            let late = result != nil
            begun = true
            lock.unlock()
            guard !late else { return }
            guard paper.width - 2 * margin > 20, paper.height - 2 * margin > 20 else {
                return give(up: Problem("The PDF could not be saved."))
            }
            deadline = Date().addingTimeInterval(request.limit)
            let watch = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.look() }
            RunLoop.main.add(watch, forMode: .common)
            self.watch = watch
            if case .folder = request.reach {
                WebPDF.fenced { [weak self] fence in
                    // With no fence nothing is loaded at all, rather than risk the page asking the internet.
                    guard let fence else { self?.give(up: Problem("The PDF could not be made.")); return }
                    self?.load(fence)
                }
            } else {
                load(nil)
            }
        }

        private func load(_ fence: WKContentRuleList?) {
            guard step == .waiting else { return }
            step = .loading
            let setup = WKWebViewConfiguration()
            setup.websiteDataStore = .nonPersistent()
            setup.preferences.shouldPrintBackgrounds = true
            setup.mediaTypesRequiringUserActionForPlayback = .all
            // Sites that ask which browser is calling are told Safari, whose workings these are.
            setup.applicationNameForUserAgent = "Version/18.0 Safari/605.1.15"
            let page = WKWebpagePreferences()
            page.allowsContentJavaScript = !isFile
            setup.defaultWebpagePreferences = page
            if let fence { setup.userContentController.add(fence) }
            // The page is laid out as wide as it will be on paper, so what it loads is what is printed.
            let size = CGSize(width: ((paper.width - 2 * margin) / WebPDF.shrink).rounded(), height: ((paper.height - 2 * margin) / WebPDF.shrink).rounded())
            let view = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: setup)
            view.navigationDelegate = self
            view.uiDelegate = self
            // Paper is light, whatever the Mac's own look.
            view.appearance = NSAppearance(named: .aqua)
            // Printing needs a window to belong to. This one is never put on screen.
            let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = view
            self.view = view
            self.window = window
            loading = view.observe(\.estimatedProgress) { [weak self] view, _ in
                guard let self, self.step == .loading else { return }
                self.progress(0.05 + 0.6 * view.estimatedProgress)
            }
            switch request.reach {
            case .folder(let folder): view.loadFileURL(request.source, allowingReadAccessTo: folder)
            case .web: view.load(URLRequest(url: request.source))
            }
        }

        /// Called ten times a second: gives up on a step that has taken too long.
        private func look() {
            guard Date() > deadline else { return }
            switch step {
            case .waiting:
                give(up: Problem("The PDF could not be made."))
            case .loading:
                // A page that has come but is still waiting for some last part is printed as it is.
                // One that has not come at all has failed.
                if arrived {
                    late = true
                    view?.stopLoading()
                    settle()
                } else {
                    give(up: Problem(isFile ? "\(name) took too long to open." : "\(name) took too long to answer."))
                }
            case .settling:
                // A page whose own getting ready has not ended is printed as it stands. One that was
                // waiting for the request's script is not: without it, it would come out wrong.
                if request.script == nil { paginate() } else { give(up: Problem("\(name) took too long to lay out.")) }
            case .printing:
                give(up: Problem("The PDF took too long to make."))
            case .done:
                break
            }
        }

        func stop() {
            stopping = true
            // A page in the middle of being printed is let finish, and then removed.
            if step != .printing { give(up: Stopped()) }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let scheme = action.request.url?.scheme?.lowercased() ?? ""
            let local = ["file", "about", "data", "blob"].contains(scheme)
            decisionHandler(local || (!isFile && ["http", "https"].contains(scheme)) ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            guard response.isForMainFrame else { return decisionHandler(.allow) }
            if let answer = response.response as? HTTPURLResponse, answer.statusCode >= 400 {
                refusal = Problem(answer.statusCode == 404 || answer.statusCode == 410
                    ? "There is no page at that address."
                    : "The site would not give the page (it answered \(answer.statusCode)).")
            } else if response.response.mimeType?.lowercased() == "application/pdf" {
                refusal = Problem("That address is a PDF already.")
            } else if !response.canShowMIMEType {
                refusal = Problem("That address is a file to download, not a page.")
            }
            decisionHandler(refusal == nil ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            arrived = true
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard step == .loading, isFile, !reread, let plain = unmarked() else { return settle() }
            // A page that does not say how its letters are stored is nearly always UTF-8 today, but is
            // read the older way, which turns every accented letter into two wrong ones. When that
            // has happened, the page is read again as UTF-8.
            let asking = "document.contentType === 'text/html' && document.characterSet !== 'UTF-8' && !document.querySelector('meta[charset], meta[http-equiv=\"content-type\" i]')"
            webView.evaluateJavaScript(asking, in: nil, in: .defaultClient) { [weak self] result in
                guard let self, self.step == .loading else { return }
                guard case .success(let wrong) = result, wrong as? Bool == true else { return self.settle() }
                self.reread = true
                webView.load(plain, mimeType: "text/html", characterEncodingName: "utf-8", baseURL: self.request.source)
            }
        }

        /// The bytes of the file being loaded, when they are UTF-8 with letters in them that plain
        /// English has no need of. Nil otherwise, and for a file too large to be worth the look.
        private func unmarked() -> Data? {
            guard request.source.bytes < 32 << 20, let data = try? Data(contentsOf: request.source), data.contains(where: { $0 >= 0x80 }),
                  !data.starts(with: [0xEF, 0xBB, 0xBF]), String(data: data, encoding: .utf8) != nil
            else { return nil }
            return data
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            failed(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            failed(error)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            give(up: Problem("\(name) could not be shown."))
        }

        /// A page that asks for the camera or the microphone is told no, and nobody is asked.
        func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
            decisionHandler(.deny)
        }

        private func failed(_ error: Error) {
            guard step == .loading else { return }
            if let refusal { return give(up: refusal) }
            let code = (error as NSError).code
            // Loading that was stopped on purpose, by the time limit, is not a failure of the page.
            if (error as NSError).domain == NSURLErrorDomain, code == NSURLErrorCancelled { return }
            if isFile { return give(up: Problem("\(name) could not be opened.")) }
            switch code {
            case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorDataNotAllowed:
                give(up: Problem("This Mac is not connected to the internet."))
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed, NSURLErrorBadURL, NSURLErrorUnsupportedURL:
                give(up: Problem("No site was found at \(name). Check the address."))
            case NSURLErrorTimedOut:
                give(up: Problem("\(name) took too long to answer."))
            case NSURLErrorCannotConnectToHost:
                give(up: Problem("\(name) did not answer."))
            case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateUntrusted,
                 NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid, NSURLErrorClientCertificateRejected,
                 NSURLErrorClientCertificateRequired, NSURLErrorAppTransportSecurityRequiresSecureConnection:
                give(up: Problem("A safe connection to \(name) could not be made."))
            default:
                give(up: Problem("The page at \(name) could not be loaded."))
            }
        }

        // MARK: Settling

        /// What is run in every page before it is printed. It asks for pictures the page was putting
        /// off until they were scrolled to, waits a while for them and for the page's own fonts, and runs
        /// the request's own script. In a page that is a file, a link to another file or to a place in
        /// the page itself is taken off its words: in the PDF it would only say where on this Mac the
        /// file was. Last it sees to a page far wider than its paper: a browser shrinks a wide page to
        /// fit, to half size at most, and prints a short page wider than that as nothing at all. Such a
        /// page is cut off at its right edge instead. If the request's script goes wrong, the page is
        /// printed as it then stands.
        private static let settling = """
        const pause = time => new Promise(done => setTimeout(done, time));
        for (const late of document.querySelectorAll('img[loading], iframe[loading]')) late.loading = 'eager';
        const coming = Array.from(document.images).filter(picture => !picture.complete).map(picture => new Promise(done => {
            picture.addEventListener('load', done);
            picture.addEventListener('error', done);
        }));
        if (coming.length) await Promise.race([Promise.all(coming), pause(patience)]);
        if (document.fonts && document.fonts.ready) await Promise.race([document.fonts.ready, pause(patience)]);
        let answer = null, trouble = '';
        try { answer = await own(); } catch (error) { trouble = String(error); }
        if (local) for (const link of document.querySelectorAll('a[href]')) if (link.protocol === 'file:') link.removeAttribute('href');
        const root = document.documentElement;
        if (root.scrollWidth > window.innerWidth * 1.6) {
            const cut = document.createElement('style');
            cut.textContent = 'html { overflow: hidden !important; }';
            (document.head || root).appendChild(cut);
        }
        return [document.title || '', answer, trouble];
        """

        private func settle() {
            guard step == .loading, let view else { return }
            step = .settling
            progress(0.7)
            deadline = Date().addingTimeInterval(request.script == nil ? 15 : 90)
            let body = "const own = async () => {\n\(request.script ?? "")\n};\n" + Printer.settling
            // The script runs apart from the page's own, which cannot see it or change what it does.
            view.callAsyncJavaScript(body, arguments: ["patience": isFile || late ? 1000 : 5000, "local": isFile], in: nil, in: .defaultClient) { [weak self] result in
                guard let self, self.step == .settling else { return }
                if case .success(let value) = result, let parts = value as? [Any], parts.count == 3 {
                    self.title = (parts[0] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if let sheet = (parts[1] as? [Any])?.compactMap({ ($0 as? NSNumber)?.doubleValue }), sheet.count == 3,
                       sheet[0] - 2 * sheet[2] > 20, sheet[1] - 2 * sheet[2] > 20, sheet[2] >= 0 {
                        self.paper = CGSize(width: sheet[0], height: sheet[1])
                        self.margin = CGFloat(sheet[2])
                    }
                }
                self.paginate()
            }
        }

        // MARK: Printing

        private func paginate() {
            guard step == .settling, let view, let window else { return }
            step = .printing
            progress(0.8)
            deadline = Date().addingTimeInterval(120)
            let sheet = NSPrintInfo()
            sheet.paperSize = paper
            sheet.topMargin = margin
            sheet.bottomMargin = margin
            sheet.leftMargin = margin
            sheet.rightMargin = margin
            sheet.isHorizontallyCentered = false
            sheet.isVerticallyCentered = false
            sheet.jobDisposition = .save
            sheet.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = place
            let job = view.printOperation(with: sheet)
            job.showsPrintPanel = false
            job.showsProgressPanel = false
            // What the PDF is called inside: the page's title, as it stood when its script had run.
            job.jobTitle = title.isEmpty ? name : title
            job.runModal(for: window, delegate: self, didRun: #selector(printed(_:success:contextInfo:)), contextInfo: nil)
        }

        /// macOS prints on a thread of its own and says so there, so the news is carried to the main one.
        @objc private func printed(_ job: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
            DispatchQueue.main.async { self.wrote(success) }
        }

        private func wrote(_ success: Bool) {
            guard step == .printing else {
                // It was given up on while it printed: what it has only now written is removed.
                try? FileManager.default.removeItem(at: place)
                return
            }
            if stopping { return give(up: Stopped()) }
            let pages = CGPDFDocument(place as CFURL)?.numberOfPages ?? 0
            guard success, pages > 0 else { return give(up: Problem("The PDF could not be saved.")) }
            progress(1)
            end(.success(Made(pages: pages, title: title)))
        }

        func give(up error: Error) {
            end(.failure(error))
        }

        private func end(_ outcome: Result<Made, Error>) {
            lock.lock()
            let first = result == nil
            if first { result = outcome }
            lock.unlock()
            guard first else { return }
            if case .failure = outcome { try? FileManager.default.removeItem(at: place) }
            step = .done
            watch?.invalidate()
            watch = nil
            loading = nil
            view?.navigationDelegate = nil
            view?.uiDelegate = nil
            view?.stopLoading()
            window?.contentView = nil
            window?.close()
            view = nil
            window = nil
            over.signal()
        }
    }
}

// MARK: - Web Page to PDF

extension WebPDF {
    /// What Web Page to PDF made.
    struct Saved: Equatable {
        var file: URL
        var pages: Int
        var title: String
    }

    /// What a person typed as an address, made whole: "example.com" becomes "https://example.com", and
    /// the path of a page saved on this Mac becomes that file. Nil when it is no address at all.
    static func address(_ typed: String) -> URL? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("/") || text.hasPrefix("~") {
            return URL(fileURLWithPath: (text as NSString).expandingTildeInPath)
        }
        guard !text.contains(where: \.isWhitespace) else { return nil }
        var whole = text
        if text.lowercased().hasPrefix("file:") {
            guard let url = URL(string: text), url.isFileURL, !url.path.isEmpty else { return nil }
            return url
        } else if let mark = text.range(of: "://") {
            guard ["http", "https"].contains(text[..<mark.lowerBound].lowercased()) else { return nil }
        } else {
            // "mailto:someone" is not a page, but "localhost:8080" and "example.com:8080/page" are.
            if let colon = text.firstIndex(of: ":") {
                let port = text[text.index(after: colon)...].prefix { $0 != "/" }
                guard !port.isEmpty, port.allSatisfy(\.isNumber) else { return nil }
            }
            // A site on this Mac itself is asked plainly; any other, safely.
            let host = text.prefix { $0 != "/" && $0 != ":" }.lowercased()
            let here = host == "localhost" || (host.split(separator: ".").count == 4 && host.allSatisfy { $0.isNumber || $0 == "." })
            whole = (here ? "http://" : "https://") + text
        }
        guard let url = URL(string: whole), let host = url.host, !host.isEmpty, host.contains(".") || host.contains(":") || host == "localhost" else { return nil }
        return url
    }

    /// A name for the PDF of a page: its title, or else the name of its site or file, with nothing in it
    /// that a file name cannot hold.
    static func name(title: String, of address: URL) -> String {
        var name = title.components(separatedBy: .newlines).joined(separator: " ")
        for mark in ["/", ":", "\\"] { name = name.replacingOccurrences(of: mark, with: "-") }
        name = name.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        while name.hasPrefix(".") { name.removeFirst() }
        if name.count > 80 { name = String(name.prefix(80)).trimmingCharacters(in: .whitespaces) }
        if !name.isEmpty { return name }
        if address.isFileURL { return address.deletingPathExtension().lastPathComponent }
        let host = address.host ?? ""
        return host.isEmpty ? "Web page" : (host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
    }

    /// Loads the page at `address` and saves it as a PDF in `folder`, named after the page's title.
    /// A page on the internet is given what it asks for, as in a browser; a page that is a file on
    /// this Mac is given only the files beside it. `paper` and `margin` are as in Documents to PDF.
    static func save(
        page address: URL, into folder: URL, paper: String = "a4", margin: String = "normal", limit: TimeInterval = 30,
        progress: @escaping (Double) -> Void = { _ in }, stopped: () -> Bool = { false }
    ) throws -> Saved {
        if address.isFileURL, !FileManager.default.fileExists(atPath: address.path) {
            throw Problem("\(address.lastPathComponent) is not there.")
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw Problem("The folder for new files could not be made.")
        }
        let request = Request(
            source: address, reach: address.isFileURL ? .folder(address.deletingLastPathComponent()) : .web,
            paper: DocumentsToPDF.paper(paper), margin: DocumentsToPDF.margin(margin), limit: limit
        )
        // The name is not known until the page has loaded, so the PDF is made under another and moved.
        let draft = FileManager.default.temporaryDirectory.appendingPathComponent("Dotbelt-\(UUID().uuidString).pdf")
        do {
            let made = try save(request, to: draft, progress: progress, stopped: stopped)
            let job = Job(inputs: [], settings: Settings(), folder: folder)
            let place = job.place(name(title: made.title, of: address), "pdf")
            try FileManager.default.moveItem(at: draft, to: place)
            return Saved(file: place, pages: made.pages, title: made.title)
        } catch {
            try? FileManager.default.removeItem(at: draft)
            throw error is Stopped || error is Problem ? error : Problem("The PDF could not be saved.")
        }
    }
}
