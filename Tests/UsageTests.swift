import XCTest

@testable import Tern

final class UsageTests: XCTestCase {
  func testQuota() throws {
    let now = Date()
    let quota = try XCTUnwrap(
      SubscriptionUsage(
        fields: ["upload": 1, "download": 2, "total": 4],
        names: ["剩余流量：89.08 GB", "距离下次重置剩余：25 天"], sampled: now))
    XCTAssertEqual(quota.fraction, 0.75)
    XCTAssertEqual(quota.resetLabel(at: now), "25 天后重置")
    XCTAssertEqual(
      quota.resetLabel(at: Calendar.current.date(byAdding: .day, value: 26, to: now)!), "请刷新订阅")
    XCTAssertNil(quota.cycle)
    XCTAssertNotNil(
      try JSONDecoder().decode(SubscriptionUsage.self, from: JSONEncoder().encode(quota)).amount)
  }

  func testLegacy() throws {
    let source = Source(
      updated: .now, data: Data(#"[{"name":"剩余流量：89.08 GB"},{"name":"距离下次重置剩余：25 天"}]"#.utf8))
    XCTAssertEqual(source.cachedUsage?.amount, "剩余 89.08 GB")
    XCTAssertNil(source.cachedUsage?.fraction)
    XCTAssertNil(SubscriptionUsage(fields: ["total": 0], names: ["套餐到期：2027-01-01"], sampled: .now))
    let cycle = SubscriptionUsage(
      fields: ["upload": 3, "download": 3, "total": 4],
      names: ["每月20日重置"], sampled: .now)
    XCTAssertEqual(cycle?.fraction, 1)
    XCTAssertEqual(cycle?.resetLabel(at: .now), "每月20日重置")
  }
}
