import Testing
@testable import VentraCore

@Suite struct SMCValueTests {
  @Test func fourCCRoundTrips() {
    let key = FourCC("F0Ac")
    #expect(key.rawValue == 0x4630_4163)
    #expect(key.description == "F0Ac")
    #expect(FourCC("flt ").description == "flt ")
  }

  @Test func fltIsLittleEndianFloat() throws {
    // 2500.0 = 0x451C4000
    let v = SMCValue(type: SMCValue.flt, bytes: [0x00, 0x40, 0x1C, 0x45])
    #expect(try v.doubleValue() == 2500)
    #expect(try SMCValue.encode(2500, as: SMCValue.flt).bytes == [0x00, 0x40, 0x1C, 0x45])
  }

  @Test func fpe2IsBigEndianFixedPoint() throws {
    // 6000 rpm * 4 = 24000 = 0x5DC0
    let v = SMCValue(type: SMCValue.fpe2, bytes: [0x5D, 0xC0])
    #expect(try v.doubleValue() == 6000)
    #expect(try SMCValue.encode(6000, as: SMCValue.fpe2).bytes == [0x5D, 0xC0])
    #expect(try SMCValue.encode(1234.25, as: SMCValue.fpe2).doubleValue() == 1234.25)
  }

  @Test func unsignedIntsAreBigEndian() throws {
    #expect(try SMCValue(type: SMCValue.ui8, bytes: [3]).doubleValue() == 3)
    #expect(try SMCValue(type: SMCValue.ui16, bytes: [0x01, 0x02]).doubleValue() == 258)
    #expect(try SMCValue(type: SMCValue.ui32, bytes: [0, 0, 0x01, 0x00]).doubleValue() == 256)
    #expect(try SMCValue.encode(1, as: SMCValue.ui8).bytes == [1])
    #expect(try SMCValue.encode(258, as: SMCValue.ui16).bytes == [0x01, 0x02])
    #expect(try SMCValue.encode(256, as: SMCValue.ui32).bytes == [0, 0, 0x01, 0x00])
  }

  @Test func integerEncodingClamps() throws {
    #expect(try SMCValue.encode(300, as: SMCValue.ui8).bytes == [255])
    #expect(try SMCValue.encode(-5, as: SMCValue.ui8).bytes == [0])
  }

  @Test func unsupportedAndShortValuesThrow() {
    #expect(throws: SMCValueError.unsupportedType("sp78")) {
      try SMCValue(type: FourCC("sp78"), bytes: [0, 0]).doubleValue()
    }
    #expect(throws: SMCValueError.sizeMismatch(type: "flt ", expected: 4, got: 2)) {
      try SMCValue(type: SMCValue.flt, bytes: [0, 0]).doubleValue()
    }
  }

  @Test func keyDataLayout() {
    var data = SMCKeyData()
    #expect(data.raw.count == 80)
    data.key = FourCC("F0Tg").rawValue
    data.dataSize = 4
    data.command = 6
    data.bytes = [1, 2, 3, 4]
    #expect(Array(data.raw[0..<4]) == [0x67, 0x54, 0x30, 0x46])  // native (LE) UInt32 "F0Tg"
    #expect(Array(data.raw[28..<32]) == [4, 0, 0, 0])
    #expect(data.raw[42] == 6)
    #expect(Array(data.raw[48..<52]) == [1, 2, 3, 4])
  }
}
