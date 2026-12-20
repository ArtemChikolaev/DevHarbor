import Testing
@testable import HarborCore

@Test func availableIncludesPurgeableAndUsedCountsTheVolumeGroup() {
    let v = Volume(name: "Macintosh HD", capacity: 994_662_584_320, used: 902_682_722_304,
                   free: 63_980_000_000, important: 187_520_000_000)
    #expect(v.available == 187_520_000_000)
    #expect(v.purgeable == 123_540_000_000)
    #expect(v.used == 902_682_722_304)
    #expect((v.fraction * 100).rounded() == 91)
}

@Test func missingAndInconsistentVolumeValues() {
    let plain = Volume(name: "Disk", capacity: 100, used: nil, free: 20, important: nil)
    #expect(plain.available == 20 && plain.used == 80 && plain.purgeable == 0)
    #expect(Volume(name: "Disk", capacity: 100, used: nil, free: 20, important: 10).available == 20)
    #expect(Volume(name: "Disk", capacity: 100, used: nil, free: 20, important: 120).available == 100)
    #expect(Volume(name: "Disk", capacity: 0, used: nil, free: 20, important: nil).fraction == 0)
}
