import Foundation

/// Insights for the input, from cache when the input is unchanged. Blocking; call off the main thread.
/// Returns `.empty` when the provider is off or all three features are off (no process is started).
/// Throws `AIError`.
public func generateInsights(_ input: AIInput) throws -> AIInsights {
    try AIEngine.shared.generate(input)
}

/// The cached insights for exactly this input, without starting a process; nil when none are cached.
/// `.empty` when the provider or every feature is off.
public func cachedInsights(for input: AIInput) -> AIInsights? {
    AIEngine.shared.cached(for: input)
}

/// Generates insights with one CLI call per distinct prompt.
///
/// - Cache: results are stored by the SHA-256 of provider, model, system prompt and the facts payload
///   (visible entries, their shown events, stacks, enabled features). The payload has no "now"-relative
///   text, so an unchanged list never calls the model again, and the cache survives restarts.
/// - Single flight: a call for a key that is already being generated waits for that run and returns its
///   result (or its error) instead of starting a second process.
/// - Failures are remembered per key for `failureBackoff` seconds and rethrown without a new process,
///   so a broken setup does not spawn a CLI every sync. `generate(_:force: true)` skips that.
/// - Banner text: the new events of a sync are in the message but NOT in the key (else every sync after one with
///   events would miss the cache although nothing else changed). Instead the result records the event set it was asked
///   for (`bannerFor`), and while a sync has new events a cached result counts only if it was made for exactly that
///   set, so a sync with new events always gets a fresh answer. A sync without events takes any result for its key.
/// - Continuity: the most recent cached result (any key) is sent along as "previous insights", filtered
///   to visible entries. It is not part of the key.
public final class AIEngine: @unchecked Sendable {
    public static let shared = AIEngine()

    public let cache: AICache
    let runner: AIProcessRunner
    let environment: [String: String]
    let locate: @Sendable (Settings.AIProvider) -> CLILocation
    let now: @Sendable () -> Date
    public let timeout: TimeInterval
    public let failureBackoff: TimeInterval

    private let cond = NSCondition()
    private var inFlight = Set<String>()
    private var failures: [String: (at: Date, error: Error)] = [:]

    public init(cache: AICache = AICache(),
                runner: AIProcessRunner = SystemProcessRunner(),
                environment: [String: String] = ProcessInfo.processInfo.environment,
                locate: (@Sendable (Settings.AIProvider) -> CLILocation)? = nil,
                timeout: TimeInterval = 120,
                failureBackoff: TimeInterval = 300,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.cache = cache; self.runner = runner; self.environment = environment
        let env = environment
        self.locate = locate ?? { locateAICLI($0, environment: env) }
        self.timeout = timeout; self.failureBackoff = failureBackoff; self.now = now
    }

    public func cached(for input: AIInput) -> AIInsights? {
        guard let prompt = buildAIPrompt(input) else { return .empty }
        return cache.get(prompt.cacheKey).flatMap { Self.usable($0, for: prompt) ? $0 : nil }
    }

    /// A cached result serves `prompt` unless the prompt has new events the result was not written for.
    static func usable(_ hit: AIInsights, for prompt: AIPrompt) -> Bool {
        prompt.bannerSignature.isEmpty || hit.bannerFor == prompt.bannerSignature
    }

    public func generate(_ input: AIInput, force: Bool = false) throws -> AIInsights {
        guard let prompt = buildAIPrompt(input) else { return .empty }
        let key = prompt.cacheKey

        cond.lock()
        while inFlight.contains(key) { cond.wait() }
        if let hit = cache.get(key), Self.usable(hit, for: prompt) { cond.unlock(); return hit }
        if !force, let f = failures[key], now().timeIntervalSince(f.at) < failureBackoff { cond.unlock(); throw f.error }
        inFlight.insert(key)
        cond.unlock()

        let outcome: Result<AIInsights, Error>
        do {
            let previous = cache.latest()?.insights
            let text = try runCLI(prompt, previous: previous, settings: input.settings)
            let raw = try parseModelOutput(text)
            let insights = applyGuardRails(raw, prompt: prompt, generatedAt: now())
            cache.put(key, insights, provider: input.settings.provider, model: input.settings.model, now: now())
            outcome = .success(insights)
        } catch {
            outcome = .failure(error)
        }

        cond.lock()
        inFlight.remove(key)
        switch outcome {
        case .success: failures[key] = nil
        case .failure(let e): failures[key] = (now(), e)
        }
        cond.broadcast()
        cond.unlock()
        return try outcome.get()
    }

    /// The exact request that would be sent (for diagnostics and tests).
    func request(for prompt: AIPrompt, previous: AIInsights?, settings: Settings.AI, executable: String, workingDirectory: URL, minimal: Bool = false) -> AIProcessRequest {
        let message = prompt.message(previous: previous)
        switch settings.provider {
        case .codexCLI:
            let out = workingDirectory.appendingPathComponent("last-message.txt").path
            let stdin = prompt.system + "\n\n---\n\n" + message
            return AIProcessRequest(executable: executable, arguments: codexArguments(model: settings.model, lastMessageFile: out, workingDirectory: workingDirectory.path),
                                    stdin: Data(stdin.utf8), workingDirectory: workingDirectory, environment: aiChildEnvironment(environment), timeout: timeout)
        default:
            return AIProcessRequest(executable: executable, arguments: claudeArguments(system: prompt.system, model: settings.model, minimal: minimal),
                                    stdin: Data(message.utf8), workingDirectory: workingDirectory, environment: aiChildEnvironment(environment), timeout: timeout)
        }
    }

    private func runCLI(_ prompt: AIPrompt, previous: AIInsights?, settings: Settings.AI) throws -> String {
        let location = locate(settings.provider)
        guard let exe = location.path else { throw AIError.cliNotFound(provider: settings.provider, tried: location.tried) }

        // A fresh, empty working directory: the CLI never runs inside the user's repositories.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("notriage-ai-\(UUID().uuidString)", isDirectory: true)
        do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) } catch {
            throw AIError.launchFailed("could not create a working directory: \(error.localizedDescription)")
        }
        defer { try? FileManager.default.removeItem(at: dir) }

        switch settings.provider {
        case .codexCLI:
            let req = request(for: prompt, previous: previous, settings: settings, executable: exe, workingDirectory: dir)
            let result = try runner.run(req)
            let last = (try? String(contentsOf: dir.appendingPathComponent("last-message.txt"), encoding: .utf8)) ?? ""
            if result.status != 0 {
                throw mapFailure(provider: .codexCLI, status: result.status, message: result.stderr.isEmpty ? String(decoding: result.stdout, as: UTF8.self) : result.stderr)
            }
            return last.isEmpty ? String(decoding: result.stdout, as: UTF8.self) : last
        default:
            do {
                return try claudeResultText(runner.run(request(for: prompt, previous: previous, settings: settings, executable: exe, workingDirectory: dir)))
            } catch let e where isUnknownOptionError(e) {
                // An older CLI without some of the hardening flags: retry with the essential ones (tools still off).
                return try claudeResultText(runner.run(request(for: prompt, previous: previous, settings: settings, executable: exe, workingDirectory: dir, minimal: true)))
            }
        }
    }
}
