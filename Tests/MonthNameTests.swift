import Foundation
import Testing
@testable import TuneBarCore

@Test(arguments: [
    ("2026-09-30T21:59:59Z", "Europe/Zurich", "September 2026"),
    ("2026-09-30T22:00:00Z", "Europe/Zurich", "October 2026"),
    ("2026-12-31T23:00:00Z", "Europe/Zurich", "January 2027"),
    ("2027-01-01T00:30:00Z", "America/Los_Angeles", "December 2026"),
    ("2028-02-29T12:00:00Z", "Europe/Zurich", "February 2028")
])
func namesFollowLocalCalendar(value: (String, String, String)) throws {
    let date = try #require(ISO8601DateFormatter().date(from: value.0))
    let timeZone = try #require(TimeZone(identifier: value.1))
    #expect(MonthName.current(at: date, timeZone: timeZone) == value.2)
}

@Test func decodePartialSaveReceipt() throws {
    let payload = #"{"ok":true,"results":[{"target":"favorites","name":"Favorites","status":"added"},{"target":"month","name":"October 2026","status":"failed","message":"Music rejected this song."}]}"#
    let response = try JSONDecoder().decode(BridgeResponse.self, from: Data(payload.utf8))
    #expect(response.results?.count == 2)
    #expect(response.results?.last?.status == "failed")
}
