import Testing
import Foundation
@testable import BSPCore

@Suite struct MapNamingTests {
    static let dir = URL(fileURLWithPath: "/Users/nick.dease/Documents/DOOM")

    @Test func namesBelongToOneGame() {
        #expect(MapNaming(mapName: "MAP01") == .maps)
        #expect(MapNaming(mapName: "e2m7") == .episodes)
        #expect(MapNaming(mapName: "MAP1") == nil)
        #expect(MapNaming(mapName: "START") == nil)
    }

    @Test func iwadStyleComesFromItsMaps() throws {
        for (file, style) in [("freedoom1.wad", MapNaming.episodes), ("freedoom2.wad", .maps), ("doom.wad", .episodes), ("DOOM2.WAD", .maps)] {
            let url = Self.dir.appendingPathComponent(file)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            #expect(try WadFile(contentsOf: url).mapNaming == style, "\(file)")
        }
        #expect(WadFile(kind: .pwad).mapNaming == nil)
    }

    @Test func namingIssueWhenTheGameCantPlayIt() {
        #expect(MapChecker.namingIssue(mapName: "MAP01", game: .episodes) != nil)
        #expect(MapChecker.namingIssue(mapName: "E1M1", game: .maps) != nil)
        #expect(MapChecker.namingIssue(mapName: "POOP", game: .episodes) != nil)
        #expect(MapChecker.namingIssue(mapName: "MAP45", game: .maps) != nil)
        #expect(MapChecker.namingIssue(mapName: "MAP01", game: .maps) == nil)
        #expect(MapChecker.namingIssue(mapName: "E4M9", game: .episodes) == nil)
        #expect(MapChecker.namingIssue(mapName: "POOP", game: nil) == nil)
    }

    @Test func allowedAndFreeNames() {
        #expect(MapNaming.episodes.names.count == 36 && MapNaming.episodes.names.last == "E4M9")
        #expect(MapNaming.maps.names.count == 32 && MapNaming.maps.names.last == "MAP32")
        #expect(MapNaming.isPlayable("map07", game: .maps))
        #expect(!MapNaming.isPlayable("E5M1", game: .episodes))
        #expect(MapNaming.isPlayable("E1M1", game: nil) && !MapNaming.isPlayable("POOP", game: nil))
        #expect(MapNaming.firstFree(game: .episodes, used: ["E1M1", "E1M2"]) == "E1M3")
        #expect(MapNaming.firstFree(game: .maps, used: Set(MapNaming.maps.names)) == nil)
    }
}

@Suite struct MapRenameTests {
    @Test func renameMarkerAndValidate() throws {
        var wad = WadFile(kind: .pwad)
        DoomMapCodec.store(MapData(name: "MAP01"), in: &wad)
        #expect(DoomMapCodec.rename(mapNamed: "MAP01", to: "e1m1", in: &wad))
        #expect(DoomMapCodec.maps(in: wad).map(\.name) == ["E1M1"])
        #expect(!DoomMapCodec.rename(mapNamed: "MAP01", to: "E1M2", in: &wad))
        let reread = try WadFile(data: wad.serialized())
        #expect(DoomMapCodec.maps(in: reread).map(\.name) == ["E1M1"])
    }
}
