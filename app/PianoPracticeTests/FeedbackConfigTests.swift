import Foundation
import Testing
@testable import PianoPractice

/// AirFeedback's settings (Feedback/).
struct FeedbackConfigTests {
    @Test func reportsGoOverHttpsWithTheAppKey() {
        #expect(FeedbackConfig.endpoint.scheme == "https")
        #expect(URL(string: CrashReporting.endpoint)?.scheme == "https")
        #expect(!FeedbackConfig.appKey.isEmpty)
        #expect(FeedbackConfig.teamID?.count == 10)
    }

    /// The unit tests run hosted in the app; its launch must not start crash reporting.
    @Test func crashReportingIsOffUnderTests() {
        #expect(!CrashReporting.isEnabled)
    }
}
