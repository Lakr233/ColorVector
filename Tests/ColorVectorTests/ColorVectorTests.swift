import ColorVector
import Foundation
import XCTest

private struct SplitMix64 {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func range(_ lo: Double, _ hi: Double) -> Double {
        lo + Double(next() >> 11) * 0x1.0p-53 * (hi - lo)
    }
}

final class ColorVectorTests: XCTestCase {
    private func assertSendable<T: Sendable>(_: T.Type) {}

    private func assertBits(_ lhs: ColorVector, _ rhs: SIMD4<UInt64>, space: ColorVector.Space) {
        XCTAssertEqual(lhs.space, space)
        for i in 0 ..< 4 { XCTAssertEqual(lhs.v[i].bitPattern, rhs[i]) }
    }

    func testPublicAPIAndWireContract() throws {
        assertSendable(ColorVector.self)
        assertSendable(ColorVector.Space.self)
        ColorConversion.initialize()

        XCTAssertEqual(ColorVector.Space.allCases, [.rgb, .lch, .lab, .xyz])
        XCTAssertEqual(ColorVector.Space.allCases.map(\.rawValue), ["rgb", "lch", "lab", "xyz"])
        XCTAssertNil(ColorVector.Space(rawValue: "RGB"))

        var c = ColorVector()
        XCTAssertEqual(c, ColorVector(v: .init(0, 0, 0, 0), space: .rgb))
        XCTAssertEqual(c.opacity, 0)
        c.v = .init(64, 128, 192, 0.75)
        c.space = .rgb

        let rgbo: (r: Double, g: Double, b: Double, o: Double) = c.rgbo
        let rgba: (r: Double, g: Double, b: Double, a: Double) = c.rgba
        let rgb: (r: Double, g: Double, b: Double) = c.rgb
        let labo: (l: Double, a: Double, b: Double, o: Double) = c.labo
        let lab: (l: Double, a: Double, b: Double) = c.lab
        let lcho: (l: Double, c: Double, h: Double, o: Double) = c.lcho
        let lcha: (l: Double, c: Double, h: Double, a: Double) = c.lcha
        let lch: (l: Double, c: Double, h: Double) = c.lch
        let xyzo: (x: Double, y: Double, z: Double, o: Double) = c.xyzo
        let xyza: (x: Double, y: Double, z: Double, a: Double) = c.xyza
        let xyz: (x: Double, y: Double, z: Double) = c.xyz
        XCTAssertEqual([rgbo.r, rgbo.o, labo.l, lcho.h, lcho.o, xyzo.y, xyzo.o], [rgb.r, rgba.a, lab.l, lch.h, lcha.a, xyz.y, xyza.a])
        XCTAssertEqual(c.color(in: .lab).v, SIMD4(labo.l, labo.a, labo.b, labo.o))

        let encoded = try JSONEncoder().encode(c)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["v", "space"])
        XCTAssertEqual(try JSONDecoder().decode(ColorVector.self, from: encoded), c)
        XCTAssertThrowsError(try JSONDecoder().decode(ColorVector.self, from: Data(#"{"v":[0,0,0,1],"space":"hsl"}"#.utf8)))

        let negZero = ColorVector(v: .init(-0.0, 0, 0, 0), space: .rgb)
        let posZero = ColorVector(v: .init(0.0, 0, 0, 0), space: .rgb)
        XCTAssertEqual(negZero, posZero)
        XCTAssertEqual(Set([negZero, posZero, ColorVector(v: .zero, space: .lab)]).count, 2)
        XCTAssertNotEqual(ColorVector(v: .init(.nan, 0, 0, 1)), ColorVector(v: .init(.nan, 0, 0, 1)))
    }

    func testBitExactBaselineOracleAndMultiHop() {
        var rng = SplitMix64(state: 0xC010_2026_2024_0703)
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        func mix(_ value: UInt64) {
            var v = value
            for _ in 0 ..< 8 { hash ^= v & 0xFF; hash &*= 0x1000_0000_01B3; v >>= 8 }
        }
        for from in ColorVector.Space.allCases {
            for idx in 0 ..< 256 {
                let v: SIMD4<Double> = switch idx % 4 {
                case 0: .init(rng.range(0, 255), rng.range(0, 255), rng.range(0, 255), rng.range(0, 1))
                case 1: .init(rng.range(0, 100), rng.range(-128, 128), rng.range(-128, 128), rng.range(0, 1))
                case 2: .init(rng.range(0, 100), rng.range(0, 150), rng.range(0, 360), rng.range(0, 1))
                default: .init(rng.range(-50, 400), rng.range(-150, 400), rng.range(-150, 400), rng.range(-1, 2))
                }
                let src = ColorVector(v: v, space: from)
                for to in ColorVector.Space.allCases {
                    let out = ColorConversion.convert(src, to: to)
                    for i in 0 ..< 4 { mix(out.v[i].isNaN ? 0x7FF8_0000_0000_0000 : out.v[i].bitPattern) }
                    for b in out.space.rawValue.utf8 { hash ^= UInt64(b); hash &*= 0x1000_0000_01B3 }
                }
            }
        }
        XCTAssertEqual(hash, 0x0229_5ED0_E45A_ADCE)

        let probe = ColorVector(v: .init(123.4, 56.7, 210.9, 0.6), space: .rgb)
        let manualLCH = probe.color(in: .xyz).color(in: .lab).color(in: .lch)
        assertBits(probe.color(in: .lch), .init(manualLCH.v.x.bitPattern, manualLCH.v.y.bitPattern, manualLCH.v.z.bitPattern, manualLCH.v.w.bitPattern), space: .lch)
        let manualRGB = manualLCH.color(in: .lab).color(in: .xyz).color(in: .rgb)
        assertBits(manualLCH.color(in: .rgb), .init(manualRGB.v.x.bitPattern, manualRGB.v.y.bitPattern, manualRGB.v.z.bitPattern, manualRGB.v.w.bitPattern), space: .rgb)
    }

    func testEdgeCasesResidualsOutOfGamutAndConcurrency() async {
        assertBits(ColorVector(v: .init(0, 0, 0, 1), space: .rgb).color(in: .lch), .init(0xBE6E_1094_D000_0000, 0, 0x4076_8000_0000_0000, 0x3FF0_0000_0000_0000), space: .lch)
        assertBits(ColorVector(v: .init(255, 255, 255, 1), space: .rgb).color(in: .xyz), .init(0x4057_C333_3333_3333, 0x4059_0000_0000_0000, 0x405B_3999_9999_9999, 0x3FF0_0000_0000_0000), space: .xyz)
        assertBits(ColorVector(v: .init(255, 255, 255, 1), space: .rgb).color(in: .lch), .init(0x4059_0000_0000_0000, 0x3F87_E244_711A_801B, 0x4072_8D01_BEF1_180E, 0x3FF0_0000_0000_0000), space: .lch)
        assertBits(ColorVector(v: .init(128, 128, 128, 0.5), space: .rgb).color(in: .lch), .init(0x404A_CAE1_B8D2_C25E, 0x3F7C_A78A_7CCD_4A0E, 0x4072_8D01_BEF1_2361, 0x3FE0_0000_0000_0000), space: .lch)
        assertBits(ColorVector(v: .init(0, 0, 0, 1), space: .lab).color(in: .xyz), .init(0x3E39_4EDA_3F18_D223, 0x3E3A_A078_EF6E_4BF1, 0x3E3C_FDFA_CA25_ACD3, 0x3FF0_0000_0000_0000), space: .xyz)
        assertBits(ColorVector(v: .init(50, -0.0, 0.0, 1), space: .lab).color(in: .lch), .init(0x4049_0000_0000_0000, 0, 0x4066_8000_0000_0000, 0x3FF0_0000_0000_0000), space: .lch)
        assertBits(ColorVector(v: .init(50, 50, 360, 1), space: .lch).color(in: .lab), .init(0x4049_0000_0000_0000, 0x4049_0000_0000_0000, 0xBE88_05AE_DB93_9BB0, 0x3FF0_0000_0000_0000), space: .lab)
        assertBits(ColorVector(v: .init(50, 1e200, 1e200, 1), space: .lab).color(in: .lch), .init(0x4049_0000_0000_0000, 0x7FF0_0000_0000_0000, 0x4046_8000_0000_0000, 0x3FF0_0000_0000_0000), space: .lch)

        XCTAssertGreaterThan(ColorVector(v: .init(0, 0, 255, 1), space: .rgb).lch.c, 130)

        let outOfGamut = ColorVector(v: .init(50, 110, -90, 0.6), space: .lab)
        let oogRGB = outOfGamut.color(in: .rgb)
        XCTAssertTrue(oogRGB.v.x > 255 || oogRGB.v.y < 0 || oogRGB.v.z > 255)
        let oogBack = oogRGB.color(in: .lab)
        for i in 0 ..< 4 { XCTAssertEqual(oogBack.v[i], outOfGamut.v[i], accuracy: 0.1) }

        let nanX = ColorVector(v: .init(.nan, 50, 50, 0.5), space: .xyz).color(in: .lab)
        XCTAssertTrue(nanX.v.x.isFinite && nanX.v.y.isNaN && nanX.v.z.isFinite && nanX.opacity == 0.5)
        let infRGB = ColorVector(v: .init(.infinity, .infinity, .infinity, 1), space: .xyz).color(in: .rgb)
        XCTAssertTrue(infRGB.v.x.isNaN && infRGB.v.y.isNaN && infRGB.v.z.isNaN && infRGB.v.w == 1)

        let opacities: [Double] = [0, -0.0, 0.5, -1.5, 2.5, .infinity, -.infinity]
        for from in ColorVector.Space.allCases {
            let special = ColorVector(v: .init(-0.0, .infinity, -.infinity, -0.0), space: from)
            let id = special.color(in: from)
            for i in 0 ..< 4 { XCTAssertEqual(id.v[i].bitPattern, special.v[i].bitPattern) }
            for to in ColorVector.Space.allCases {
                for o in opacities {
                    XCTAssertEqual(ColorVector(v: .init(50, 20, 30, o), space: from).color(in: to).v.w.bitPattern, o.bitPattern)
                }
            }
        }

        await withTaskGroup(of: ColorVector.self) { group in
            for i in 0 ..< 64 {
                group.addTask {
                    ColorConversion.initialize()
                    return ColorVector(v: .init(Double(i * 3), 120, 240, 0.5), space: .rgb).color(in: ColorVector.Space.allCases[i % ColorVector.Space.allCases.count])
                }
            }
            var count = 0
            for await value in group { XCTAssertEqual(value.opacity, 0.5); count += 1 }
            XCTAssertEqual(count, 64)
        }
    }
}
