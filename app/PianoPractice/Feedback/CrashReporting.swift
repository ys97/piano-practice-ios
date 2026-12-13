import Foundation

/// AirFeedback's crash reports (AirCrashReports.swift): MetricKit hands a crash to a later launch, which sends
/// it with the same public App Key as the feedback form (设置 → 意见反馈).
enum CrashReporting {
    /// The `crashEndpoint` of `workers app-key`.
    static let endpoint = "https://apps.air.build/v1/ingest/crashes"

    /// Off in UI-test mode and while the app hosts the unit tests, so test runs stay off the network.
    static var isEnabled: Bool {
        !TestMode.isOn && ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
    }

    /// Call once at launch.
    static func start() {
        guard isEnabled else { return }
        AirCrashReports.start(apiKey: FeedbackConfig.appKey, endpoint: endpoint, teamID: FeedbackConfig.teamID)
    }
}
