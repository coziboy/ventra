import Testing
@testable import VentraCore

@Suite struct TestedHardwareTests {
  @Test func readsAModelIdentifier() throws {
    let model = try #require(TestedHardware.currentModel)
    #expect(model.contains(","))  // e.g. "Mac14,7"
  }

  @Test func knowsTestedModels() {
    #expect(TestedHardware.isTested("Mac14,7"))
    #expect(!TestedHardware.isTested("Mac99,1"))
    #expect(!TestedHardware.isTested(nil))
  }
}
