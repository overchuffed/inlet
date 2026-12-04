import Foundation
import Combine

final class FeedSettings: ObservableObject {
    static let shared = FeedSettings()

    @Pref("feed.githubEnabled", true) var githubEnabled: Bool
    @Pref("feed.githubRepos", []) var githubRepos: [String]
    @Pref("feed.githubInterval", 45.0) var githubInterval: Double
    @Pref("feed.githubFastInterval", 15.0) var githubFastInterval: Double

    @Pref("feed.vercelEnabled", true) var vercelEnabled: Bool
    @Pref("feed.vercelInterval", 60.0) var vercelInterval: Double
    @Pref("feed.vercelFastInterval", 15.0) var vercelFastInterval: Double

    @Pref("feed.simulatorEnabled", true) var simulatorEnabled: Bool
    @Pref("feed.simulatorInterval", 20.0) var simulatorInterval: Double

    var githubReposText: String {
        get { githubRepos.joined(separator: ", ") }
        set {
            githubRepos = newValue.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" })
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { $0.contains("/") }
        }
    }
}
