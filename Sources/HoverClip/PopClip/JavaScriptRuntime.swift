import Foundation
import JavaScriptCore
import AppKit
import os

/// Native JavaScriptCore runtime bridging the PopClip JS Extension API with:
/// - True non-blocking async Promise bridge for `fetch()` and `require('axios')` (HTTP/HTTPS only, 4MB cap, task cancellation)
/// - Canonical bundle-contained `require('./...')` (prevents `../` and symlink traversal)
/// - Single-settlement deadline timer and `defineExtension` / CommonJS / inline snippet support
public final class JavaScriptRuntime {
    public struct ExecutionOutcome: Sendable {
        public let result: ActionExecutionResult
        public let returnValue: String?
    }

    private static let maxHTTPResponseBytes = 4 * 1024 * 1024

    public static func execute(
        code: String,
        isModule: Bool,
        actionID: String? = nil,
        bundleURL: URL,
        context: SelectionContext,
        matchedText: String,
        options: [String: Any],
        timeoutSeconds: Double = 12.0
    ) async -> ExecutionOutcome {
        // Snapshot Sendable-safe options map for transfer onto JS worker queue
        let serializedOptionsJSON: String = {
            if JSONSerialization.isValidJSONObject(options),
               let data = try? JSONSerialization.data(withJSONObject: options),
               let str = String(data: data, encoding: .utf8) {
                return str
            }
            return "{}"
        }()

        return await withCheckedContinuation { continuation in
            let stateLock = OSAllocatedUnfairLock(initialState: (
                settled: false,
                activeTasks: [URLSessionDataTask](),
                explicitResult: Optional<ActionExecutionResult>.none,
                deadlineTimer: Optional<DispatchSourceTimer>.none
            ))

            func settleOnce(_ outcome: ExecutionOutcome) {
                let cleanup: (tasks: [URLSessionDataTask], timer: DispatchSourceTimer?)? = stateLock.withLock { st in
                    if st.settled { return nil }
                    st.settled = true
                    let tasks = st.activeTasks
                    st.activeTasks.removeAll()
                    let timer = st.deadlineTimer
                    st.deadlineTimer = nil
                    return (tasks, timer)
                }
                guard let cleanup else { return }
                cleanup.timer?.cancel()
                for task in cleanup.tasks { task.cancel() }
                continuation.resume(returning: outcome)
            }

            let workerQueue = DispatchQueue(label: "com.hoverclip.js.\(UUID().uuidString)", qos: .userInitiated)

            // Monotonic wall-clock deadline timer retained by stateLock until settled
            let deadlineTimer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
            deadlineTimer.schedule(deadline: .now() + timeoutSeconds)
            deadlineTimer.setEventHandler {
                settleOnce(ExecutionOutcome(result: .failure("JS 插件执行超时（>\(Int(max(1, timeoutSeconds.rounded())))s）"), returnValue: nil))
            }
            stateLock.withLock { $0.deadlineTimer = deadlineTimer }
            deadlineTimer.resume()

            workerQueue.async {
                guard let jsContext = JSContext() else {
                    deadlineTimer.cancel()
                    settleOnce(ExecutionOutcome(result: .failure("无法初始化 JavaScriptCore 引擎"), returnValue: nil))
                    return
                }

                var jsExceptionMessage: String?
                jsContext.exceptionHandler = { _, exception in
                    jsExceptionMessage = exception?.toString() ?? "Unknown JS error"
                }

                let targetPID = context.pid

                let consoleLog: @convention(block) (String) -> Void = { msg in
                    NSLog("[HoverClip JS] %@", msg)
                }

                let pasteBlock: @convention(block) (String) -> Void = { text in
                    Task { @MainActor in
                        let ok = PasteboardGuard.pasteTextPreservingClipboard(text, expectedPID: targetPID)
                        if !ok {
                            stateLock.withLock { $0.explicitResult = .text(text) }
                        }
                    }
                    stateLock.withLock { $0.explicitResult = .success(nil) }
                }

                let copyBlock: @convention(block) (String) -> Void = { text in
                    Task { @MainActor in
                        PasteboardGuard.writeUserString(text)
                    }
                    stateLock.withLock { $0.explicitResult = .success("已拷贝") }
                }

                let openUrlBlock: @convention(block) (String) -> Void = { urlStr in
                    guard let url = URL(string: urlStr),
                          let scheme = url.scheme?.lowercased(),
                          ["http", "https", "mailto", "dict"].contains(scheme) else {
                        return
                    }
                    Task { @MainActor in
                        _ = NSWorkspace.shared.open(url)
                    }
                    stateLock.withLock { $0.explicitResult = ActionExecutionResult.none }
                }

                let showTextBlock: @convention(block) (String) -> Void = { text in
                    stateLock.withLock { $0.explicitResult = .text(text) }
                }

                let showSuccessBlock: @convention(block) () -> Void = {
                    stateLock.withLock { $0.explicitResult = .success(nil) }
                }

                let showFailureBlock: @convention(block) () -> Void = {
                    stateLock.withLock { $0.explicitResult = .failure("操作失败") }
                }

                let pressKeyBlock: @convention(block) (String) -> Void = { combo in
                    if let parsed = PasteboardGuard.parsePopClipKeyCombo(combo) {
                        Task { @MainActor in
                            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID else { return }
                            PasteboardGuard.postKeyCombo(keyCode: parsed.keyCode, flags: parsed.flags)
                        }
                    }
                }

                // True async HTTP bridge backed by URLSession (HTTP/HTTPS only, bounded size, cancellable)
                let asyncHTTPBlock: @convention(block) (String, String, String, String, Double, JSValue) -> Void = { method, urlString, headersJSON, body, reqTimeout, callback in
                    func invokeCallback(_ payload: [String: Any]) {
                        workerQueue.async {
                            let isSettled = stateLock.withLock { $0.settled }
                            guard !isSettled else { return }
                            callback.call(withArguments: [payload])
                        }
                    }

                    guard let url = URL(string: urlString),
                          let scheme = url.scheme?.lowercased(),
                          scheme == "http" || scheme == "https" else {
                        invokeCallback(["transportError": "Blocked or invalid URL (only http/https allowed): \(urlString)"])
                        return
                    }

                    let effectiveTimeout = reqTimeout > 0 ? min(reqTimeout / 1000.0, timeoutSeconds) : timeoutSeconds
                    var request = URLRequest(url: url, timeoutInterval: effectiveTimeout)
                    request.httpMethod = method.uppercased()
                    if let hdrData = headersJSON.data(using: .utf8),
                       let hdrMap = try? JSONSerialization.jsonObject(with: hdrData) as? [String: String] {
                        for (k, v) in hdrMap {
                            request.setValue(v, forHTTPHeaderField: k)
                        }
                    }
                    if !body.isEmpty && request.httpMethod != "GET" && request.httpMethod != "HEAD" {
                        request.httpBody = body.data(using: .utf8)
                    }

                    let task = URLSession.shared.dataTask(with: request) { data, resp, err in
                        if let err {
                            invokeCallback(["transportError": err.localizedDescription])
                            return
                        }
                        if let data, data.count > Self.maxHTTPResponseBytes {
                            invokeCallback(["transportError": "Response exceeds 4 MB limit"])
                            return
                        }
                        let httpResp = resp as? HTTPURLResponse
                        let status = httpResp?.statusCode ?? 0
                        let bodyStr = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                        var respHeaders: [String: String] = [:]
                        if let allHeaders = httpResp?.allHeaderFields {
                            for (k, v) in allHeaders {
                                respHeaders["\(k)".lowercased()] = "\(v)"
                            }
                        }
                        invokeCallback([
                            "ok": (200..<300).contains(status),
                            "status": status,
                            "body": bodyStr,
                            "headers": respHeaders
                        ])
                    }

                    let shouldStart = stateLock.withLock { st -> Bool in
                        if st.settled { return false }
                        st.activeTasks.append(task)
                        return true
                    }
                    if shouldStart {
                        task.resume()
                    }
                }

                // Bundle-contained local file reader (rejects ../ and symlink escapes)
                let readLocalFileBlock: @convention(block) (String) -> String? = { relPath in
                    for suffix in ["", ".js", ".json"] {
                        if let safeURL = SafePathResolver.resolveInside(root: bundleURL, relativePath: relPath + suffix),
                           let text = try? String(contentsOf: safeURL, encoding: .utf8) {
                            return text
                        }
                    }
                    return nil
                }

                let onResolve: @convention(block) (JSValue?) -> Void = { val in
                    deadlineTimer.cancel()
                    let ret: String? = (val != nil && !val!.isUndefined && !val!.isNull) ? val!.toString() : nil
                    let explicit = stateLock.withLock { $0.explicitResult }
                    settleOnce(ExecutionOutcome(result: explicit ?? .none, returnValue: ret))
                }

                let onReject: @convention(block) (JSValue?) -> Void = { err in
                    deadlineTimer.cancel()
                    let msg = err?.toString() ?? "Promise rejected"
                    settleOnce(ExecutionOutcome(result: .failure("JS 错误: \(msg)"), returnValue: nil))
                }

                jsContext.setObject(consoleLog, forKeyedSubscript: "__hc_log" as NSString)
                jsContext.setObject(pasteBlock, forKeyedSubscript: "__hc_pasteText" as NSString)
                jsContext.setObject(copyBlock, forKeyedSubscript: "__hc_copyText" as NSString)
                jsContext.setObject(openUrlBlock, forKeyedSubscript: "__hc_openUrl" as NSString)
                jsContext.setObject(showTextBlock, forKeyedSubscript: "__hc_showText" as NSString)
                jsContext.setObject(showSuccessBlock, forKeyedSubscript: "__hc_showSuccess" as NSString)
                jsContext.setObject(showFailureBlock, forKeyedSubscript: "__hc_showFailure" as NSString)
                jsContext.setObject(pressKeyBlock, forKeyedSubscript: "__hc_pressKey" as NSString)
                jsContext.setObject(asyncHTTPBlock, forKeyedSubscript: "__hc_http_async" as NSString)
                jsContext.setObject(readLocalFileBlock, forKeyedSubscript: "__hc_readLocal" as NSString)
                jsContext.setObject(onResolve, forKeyedSubscript: "__hc_resolve" as NSString)
                jsContext.setObject(onReject, forKeyedSubscript: "__hc_reject" as NSString)

                let inputDict: [String: Any] = [
                    "text": context.text,
                    "matchedText": matchedText,
                    "html": context.html ?? "",
                    "markdown": "",
                    "data": [
                        "urls": context.detectedURLs.filter { !$0.lowercased().hasPrefix("mailto:") },
                        "emails": context.detectedEmails,
                        "paths": context.detectedPaths
                    ]
                ]
                let contextDict: [String: Any] = [
                    "appName": context.appName,
                    "appIdentifier": context.bundleIdentifier,
                    "browserUrl": context.browserURL ?? "",
                    "browserTitle": ""
                ]

                jsContext.setObject(inputDict, forKeyedSubscript: "__hc_input" as NSString)
                jsContext.setObject(serializedOptionsJSON, forKeyedSubscript: "__hc_options_json" as NSString)
                jsContext.setObject(contextDict, forKeyedSubscript: "__hc_context" as NSString)
                jsContext.setObject(actionID ?? "", forKeyedSubscript: "__hc_action_id" as NSString)

                let bootstrapJS = """
                const console = {
                    log: (...a) => __hc_log(a.map(String).join(' ')),
                    warn: (...a) => __hc_log('WARN: ' + a.map(String).join(' ')),
                    error: (...a) => __hc_log('ERR: ' + a.map(String).join(' '))
                };
                const __hc_options = JSON.parse(__hc_options_json || '{}');
                const popclip = {
                    input: __hc_input,
                    options: __hc_options,
                    context: __hc_context,
                    pasteText: (t) => __hc_pasteText(String(t ?? '')),
                    copyText: (t) => __hc_copyText(String(t ?? '')),
                    openUrl: (u) => __hc_openUrl(String(u ?? '')),
                    showText: (t) => __hc_showText(String(t ?? '')),
                    showSuccess: () => __hc_showSuccess(),
                    showFailure: () => __hc_showFailure(),
                    pressKey: (k) => __hc_pressKey(String(k ?? '')),
                    performCopy: () => __hc_pressKey('command c'),
                    performPaste: () => __hc_pressKey('command v'),
                    modifiers: { shift: false, control: false, option: false, command: false }
                };
                function defineExtension(ext) { return ext; }
                function __hc_makeHeaders(raw) {
                    const map = raw || {};
                    return {
                        get: (k) => { const v = map[String(k).toLowerCase()]; return v === undefined ? null : v; },
                        has: (k) => map[String(k).toLowerCase()] !== undefined,
                        raw: map
                    };
                }
                function fetch(url, init) {
                    init = init || {};
                    const method = (init.method || 'GET').toUpperCase();
                    const headers = JSON.stringify(init.headers || {});
                    const body = init.body ? (typeof init.body === 'string' ? init.body : JSON.stringify(init.body)) : '';
                    return new Promise((resolve, reject) => {
                        __hc_http_async(method, String(url), headers, body, 0, (res) => {
                            if (res.transportError) {
                                reject(new TypeError(res.transportError));
                                return;
                            }
                            const bodyText = String(res.body || '');
                            resolve({
                                ok: !!res.ok,
                                status: res.status || 0,
                                headers: __hc_makeHeaders(res.headers),
                                text: () => Promise.resolve(bodyText),
                                json: () => new Promise((resJ, rejJ) => {
                                    try { resJ(JSON.parse(bodyText)); } catch (e) { rejJ(e); }
                                })
                            });
                        });
                    });
                }
                function __makeAxios(defaults) {
                    defaults = defaults || {};
                    function request(config) {
                        if (typeof config === 'string') config = { url: config };
                        let url = config.url || '';
                        if (defaults.baseURL && !/^https?:\\/\\//i.test(url)) {
                            url = defaults.baseURL.replace(/\\/$/, '') + '/' + url.replace(/^\\//, '');
                        }
                        const mergedParams = Object.assign({}, defaults.params || {}, config.params || {});
                        const paramKeys = Object.keys(mergedParams);
                        if (paramKeys.length > 0) {
                            const qs = paramKeys.map(k => encodeURIComponent(k) + '=' + encodeURIComponent(mergedParams[k])).join('&');
                            if (qs) url += (url.includes('?') ? '&' : '?') + qs;
                        }
                        const method = (config.method || 'GET').toUpperCase();
                        const mergedHeaders = Object.assign({}, defaults.headers || {}, config.headers || {});
                        let body = '';
                        if (config.data !== undefined && config.data !== null) {
                            if (typeof config.data === 'string') {
                                body = config.data;
                            } else {
                                body = JSON.stringify(config.data);
                                if (!mergedHeaders['Content-Type'] && !mergedHeaders['content-type']) {
                                    mergedHeaders['Content-Type'] = 'application/json';
                                }
                            }
                        }
                        const reqTimeout = Number(config.timeout || defaults.timeout || 0);
                        const validateStatus = config.validateStatus || defaults.validateStatus || ((s) => s >= 200 && s < 300);
                        return new Promise((resolve, reject) => {
                            __hc_http_async(method, url, JSON.stringify(mergedHeaders), body, reqTimeout, (res) => {
                                if (res.transportError) {
                                    reject(new Error(res.transportError));
                                    return;
                                }
                                let parsedData = res.body;
                                if (typeof res.body === 'string' && res.body.length > 0) {
                                    try { parsedData = JSON.parse(res.body); } catch (_) {}
                                }
                                const responseObj = { data: parsedData, status: res.status || 0, headers: res.headers || {}, config };
                                if (!validateStatus(responseObj.status)) {
                                    const err = new Error('Request failed with status code ' + responseObj.status);
                                    err.response = responseObj;
                                    reject(err);
                                    return;
                                }
                                resolve(responseObj);
                            });
                        });
                    }
                    request.get = (url, cfg) => request(Object.assign({}, cfg, { method: 'GET', url }));
                    request.post = (url, data, cfg) => request(Object.assign({}, cfg, { method: 'POST', url, data }));
                    request.put = (url, data, cfg) => request(Object.assign({}, cfg, { method: 'PUT', url, data }));
                    request.delete = (url, cfg) => request(Object.assign({}, cfg, { method: 'DELETE', url }));
                    request.create = (cfg) => __makeAxios(Object.assign({}, defaults, cfg));
                    request.default = request;
                    return request;
                }
                const __axios = __makeAxios();
                function require(name) {
                    if (name === 'axios') return __axios;
                    if (!name.startsWith('./') && !name.startsWith('../')) {
                        throw new Error('Unsupported module in HoverClip JS runtime: ' + name);
                    }
                    const src = __hc_readLocal(name);
                    if (src !== null && src !== undefined) {
                        if (name.endsWith('.json')) return JSON.parse(src);
                        const m = { exports: {} };
                        const fn = new Function('exports', 'require', 'module', src);
                        fn(m.exports, require, m);
                        return m.exports;
                    }
                    throw new Error('Module not found inside extension bundle: ' + name);
                }
                """
                jsContext.evaluateScript(bootstrapJS)

                let runnerScript: String
                if isModule {
                    runnerScript = """
                    (function() {
                        const module = { exports: {} };
                        const exports = module.exports;
                        \(code)
                        const exp = module.exports || exports;
                        let actionFn = null;
                        if (typeof exp === 'function') actionFn = exp;
                        else if (typeof exp.action === 'function') actionFn = exp.action;
                        else if (exp.action && typeof exp.action.code === 'function') actionFn = exp.action.code;
                        else if (Array.isArray(exp.actions)) {
                            const matched = exp.actions.find(a => a && a.identifier && a.identifier === __hc_action_id) || exp.actions[0];
                            if (matched && typeof matched.code === 'function') actionFn = matched.code;
                            else if (typeof matched === 'function') actionFn = matched;
                        }
                        if (!actionFn) {
                            __hc_resolve(undefined);
                            return;
                        }
                        Promise.resolve(actionFn(popclip.input, popclip.options, popclip.context))
                            .then(__hc_resolve)
                            .catch(__hc_reject);
                    })();
                    """
                } else {
                    runnerScript = """
                    (async function() {
                        \(code)
                    })().then(__hc_resolve).catch(__hc_reject);
                    """
                }

                jsContext.evaluateScript(runnerScript)

                if let err = jsExceptionMessage {
                    deadlineTimer.cancel()
                    settleOnce(ExecutionOutcome(result: .failure("JS 错误: \(err)"), returnValue: nil))
                }
            }
        }
    }
}
