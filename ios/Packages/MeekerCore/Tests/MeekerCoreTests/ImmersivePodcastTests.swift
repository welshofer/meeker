import Foundation
import Testing
@testable import MeekerCore

struct ImmersivePodcastTests {
    let settings = ImmersivePodcastSettings(
        cast: [
            ImmersiveSpeaker(voiceName: "Charon", personality: .analytical, accent: .british),
            ImmersiveSpeaker(voiceName: "Zephyr", personality: .energetic, accent: .indian),
            ImmersiveSpeaker(voiceName: "Kore", personality: .calm, accent: .australian)
        ],
        music: .cinematic, effects: false, language: .hindi, pace: .relaxed,
        instructions: "Focus on the first experiment."
    )
    let report = WhitePaperReport(
        id: "wp1", actionItemId: "a1", query: "Batteries", title: "Batteries",
        markdown: "Two designs were tested in cold and warm conditions."
    )

    @Test func reportRoundTrip() throws {
        var source = report
        source.fullAudioStatus = .completed
        source.fullAudioAssetId = "audio-full"
        source.fullAudioFormat = .immersive
        source.fullAudioPodcastStyle = .interview
        source.fullAudioImmersive = settings
        let decoded = try JSONDecoder().decode(WhitePaperReport.self, from: JSONEncoder().encode(source))
        #expect(decoded == source)
        let artifact = try #require(decoded.unifiedArtifacts().first { $0.kind == .audio })
        #expect(artifact.badge == "Immersive")
        #expect(artifact.subtitle.contains("Immersive Podcast"))
        #expect(settings.cast.allSatisfy { artifact.subtitle.contains($0.voiceName) })
        var item = ActionItem(id: report.actionItemId, kind: .searchQuery, title: report.title, status: .completed)
        item.applyArtifactMetadata(from: decoded, isStandaloneBrief: false)
        #expect(ActionSyncMerger.filterActions([item], query: "immersive").count == 1)
        #expect(ResearchArtifactSummary.resolve(item: item, primaryReport: decoded).fullAudioFormat == .immersive)
    }

    @Test func recommendationsReflectSourcesAndMetadata() throws {
        var sample = report
        sample.userSources = [.init(title: "Lab notes", extractedExcerpt: "An interview transcript follows.")]
        let interview = try #require(ImmersiveRecommendation.suggestions(for: sample).first)
        #expect(interview.style == .interview)
        sample.sources = [.init(uri: "https://example.com", title: "Batteries vs capacitors")]
        let options = ImmersiveRecommendation.suggestions(for: sample)
        #expect(options.map(\.style) == [.debate, .interview])
        #expect(options[0].music == .pulse)
        #expect(options[0].reason.contains("Batteries vs capacitors"))
        sample.title = "History and evolution of batteries"
        let history = try #require(ImmersiveRecommendation.suggestions(for: sample).first)
        #expect(history.style == .storytelling)
        #expect(history.music == .cinematic)
        #expect(history.pace == .relaxed)
        sample = report
        sample.keyMetrics = [.init(label: "Duration", value: "2 h"), .init(label: "Capacity", value: "5 Ah")]
        let news = try #require(ImmersiveRecommendation.suggestions(for: sample).first)
        #expect(news.style == .newscast)
        #expect(news.reason.contains("2 key figures"))
        #expect(ImmersiveRecommendation.suggestions(for: report).map(\.style) == [.conversational, .educational])
    }

    @Test func settingsRejectInvalidCastAndExcessDirection() throws {
        let speaker = ImmersiveSpeaker(voiceName: "Kore")
        for cast in [[], [speaker], [speaker, speaker], settings.cast + [speaker], [speaker, .init(voiceName: "Unknown")]] {
            #expect(throws: (any Error).self) { try ImmersivePodcastSettings(cast: cast).validated() }
        }
        let padded = ImmersivePodcastSettings(instructions: " \n ")
        #expect(try padded.validated() == ImmersivePodcastSettings())
        let oversized = ImmersivePodcastSettings(instructions: String(repeating: "🦋", count: 301))
        #expect(throws: (any Error).self) { try oversized.validated() }
    }

    @Test func recommendationsRecognizeQuestionsAndChronology() throws {
        var sample = report
        sample.markdown = "何が起きた？ どこで？ なぜ？"
        #expect(ImmersiveRecommendation.suggestions(for: sample).first?.style == .interview)
        sample.markdown = "En 2018, 2020 y 2024 se repitió el estudio."
        let story = try #require(ImmersiveRecommendation.suggestions(for: sample).first)
        #expect(story.style == .storytelling)
        #expect(story.reason.contains("2018") && story.reason.contains("2024"))
    }

    private var client: MeekerAPIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AudioStub.self]
        return MeekerAPIClient(
            settings: CloudSettings(serverURL: "https://example.com", firebaseIdToken: "token", sandboxMode: false),
            session: URLSession(configuration: configuration)
        )
    }

    @Test func previewAndFullRenderShareSettings() async throws {
        let preview = try await client.previewImmersivePodcast(
            reportId: report.id, podcastStyle: .interview, immersive: settings, fallbackReport: report
        )
        #expect(preview == Data("preview".utf8))
        let episode = try await client.startWhitePaperFullAudio(
            reportId: report.id, voiceName: "Aoede", format: .immersive, podcastStyle: .interview,
            cohostVoiceName: "Puck", immersive: settings, force: true, fallbackReport: report
        )
        #expect(episode.fullAudioImmersive == settings)
        #expect(episode.fullAudioVoiceName == "Charon")
        #expect(episode.fullAudioCohostVoiceName == "Zephyr")
        var changed = settings
        changed.effects = true
        changed.music = .off
        changed.cast.removeLast()
        let replacement = try await client.startWhitePaperFullAudio(
            reportId: report.id, format: .immersive, podcastStyle: .interview,
            immersive: changed, force: true, fallbackReport: report
        )
        #expect(replacement.fullAudioImmersive == changed)
        let legacy = try await client.startWhitePaperFullAudio(
            reportId: report.id, format: .podcast, podcastStyle: .interview, immersive: settings, fallbackReport: report
        )
        #expect(legacy.fullAudioFormat == .podcast)
        #expect(legacy.fullAudioImmersive == nil)
    }

    @Test func previewRejectsUnexpectedResponses() async {
        for id in ["limited", "unauthorized", "json"] {
            do {
                _ = try await client.previewImmersivePodcast(reportId: id, podcastStyle: .interview, immersive: settings)
                Issue.record("Unexpected preview success for \(id)")
            } catch let error as MeekerAPIError {
                switch (id, error) {
                case ("limited", .rateLimited(12, _)), ("unauthorized", .httpError(401, _)), ("json", .decodingError):
                    break
                default:
                    Issue.record("Unexpected preview error for \(id): \(error)")
                }
            } catch {
                Issue.record(error)
            }
        }
    }
}

private final class AudioStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        func respond(_ code: Int, _ data: Data, mime: String = "application/json") {
            let http = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: ["Content-Type": mime])!
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
        switch url.path {
        case "/api/research/reports/limited/audio/preview":
            return respond(429, Data(#"{"retryAfterSeconds":12}"#.utf8))
        case "/api/research/reports/unauthorized/audio/preview":
            return respond(401, Data("{}".utf8))
        case "/api/research/reports/json/audio/preview":
            return respond(200, Data("{}".utf8))
        default: break
        }

        let stream = request.httpBodyStream ?? InputStream(data: request.httpBody ?? Data())
        stream.open()
        defer { stream.close() }
        guard let body = try? JSONSerialization.jsonObject(with: stream) as? [String: Any],
              request.httpMethod == "POST", request.value(forHTTPHeaderField: "Authorization") == "Bearer token",
              body["podcastStyle"] as? String == "interview",
              let fallback = body["fallbackReport"] as? [String: Any],
              fallback["title"] as? String == "Batteries" else { return respond(400, Data()) }
        if url.path == "/api/research/reports/wp1/audio/preview" {
            guard body["format"] as? String == "immersive", body["force"] as? Bool == false,
                  request.value(forHTTPHeaderField: "Accept")?.contains("audio/mp4") == true,
                  let config = body["immersive"] as? [String: Any],
                  config["music"] as? String == "cinematic", config["effects"] as? Bool == false,
                  (config["cast"] as? [Any])?.count == 3 else { return respond(400, Data()) }
            return respond(200, Data("preview".utf8), mime: "audio/mp4")
        }
        guard url.path == "/api/research/reports/wp1/audio" else { return respond(404, Data()) }
        let source = WhitePaperReport(id: "wp1", actionItemId: "a1", query: "Batteries", title: "Batteries")
        do {
            let encoded = try JSONEncoder().encode(source)
            var report = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
            report["fullAudioFormat"] = body["format"]
            report["fullAudioImmersive"] = body["immersive"]
            report["fullAudioVoiceName"] = body["voiceName"]
            report["fullAudioCohostVoiceName"] = body["cohostVoiceName"]
            respond(202, try JSONSerialization.data(withJSONObject: ["report": report]))
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
}
