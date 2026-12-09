import Foundation

public enum ThingCategory: String, CaseIterable, Sendable {
    case players = "Players"
    case monsters = "Monsters"
    case weapons = "Weapons"
    case ammo = "Ammo"
    case health = "Health & Armor"
    case powerups = "Powerups"
    case keys = "Keys"
    case obstacles = "Obstacles"
    case lights = "Lights"
    case decoration = "Decoration"
    case other = "Other"
}

public struct ThingDef: Hashable, Sendable, Identifiable {
    public var type: Int
    public var name: String
    public var category: ThingCategory
    public var radius: Int
    /// Sprite lump prefix plus frame, e.g. "POSSA". Rotation digit is resolved at load time.
    public var sprite: String?
    public var doom2Only: Bool
    public var id: Int { type }
}

public struct LineSpecialDef: Hashable, Sendable, Identifiable {
    public var id: Int
    public var trigger: String   // e.g. "W1", "SR", "DR"
    public var name: String
    public var category: String
    public var usesTag: Bool { !(trigger.hasPrefix("D")) && !["Exit", "Scroll"].contains(category) }
}

public struct SectorTypeDef: Hashable, Sendable, Identifiable {
    public var id: Int
    public var name: String
}

public enum GameConfig {

    public static let things: [ThingDef] = {
        func t(_ type: Int, _ name: String, _ cat: ThingCategory, _ r: Int, _ sprite: String?, d2: Bool = false) -> ThingDef {
            ThingDef(type: type, name: name, category: cat, radius: r, sprite: sprite, doom2Only: d2)
        }
        return [
            t(1, "Player 1 Start", .players, 16, "PLAYA"),
            t(2, "Player 2 Start", .players, 16, "PLAYA"),
            t(3, "Player 3 Start", .players, 16, "PLAYA"),
            t(4, "Player 4 Start", .players, 16, "PLAYA"),
            t(11, "Deathmatch Start", .players, 16, "PLAYF"),
            t(14, "Teleport Destination", .other, 20, "TFOGA"),

            t(3004, "Zombieman", .monsters, 20, "POSSA"),
            t(9, "Shotgun Guy", .monsters, 20, "SPOSA"),
            t(65, "Heavy Weapon Dude", .monsters, 20, "CPOSA", d2: true),
            t(3001, "Imp", .monsters, 20, "TROOA"),
            t(3002, "Demon", .monsters, 30, "SARGA"),
            t(58, "Spectre", .monsters, 30, "SARGA"),
            t(3006, "Lost Soul", .monsters, 16, "SKULA"),
            t(3005, "Cacodemon", .monsters, 31, "HEADA"),
            t(69, "Hell Knight", .monsters, 24, "BOS2A", d2: true),
            t(3003, "Baron of Hell", .monsters, 24, "BOSSA"),
            t(68, "Arachnotron", .monsters, 64, "BSPIA", d2: true),
            t(71, "Pain Elemental", .monsters, 31, "PAINA", d2: true),
            t(66, "Revenant", .monsters, 20, "SKELA", d2: true),
            t(67, "Mancubus", .monsters, 48, "FATTA", d2: true),
            t(64, "Arch-Vile", .monsters, 20, "VILEA", d2: true),
            t(7, "Spider Mastermind", .monsters, 128, "SPIDA"),
            t(16, "Cyberdemon", .monsters, 40, "CYBRA"),
            t(84, "Wolfenstein SS", .monsters, 20, "SSWVA", d2: true),
            t(72, "Commander Keen", .monsters, 16, "KEENA", d2: true),
            t(88, "Boss Brain", .monsters, 16, "BBRNA", d2: true),
            t(89, "Monster Spawner", .other, 20, nil, d2: true),
            t(87, "Spawn Spot", .other, 20, nil, d2: true),

            t(2005, "Chainsaw", .weapons, 20, "CSAWA"),
            t(2001, "Shotgun", .weapons, 20, "SHOTA"),
            t(82, "Super Shotgun", .weapons, 20, "SGN2A", d2: true),
            t(2002, "Chaingun", .weapons, 20, "MGUNA"),
            t(2003, "Rocket Launcher", .weapons, 20, "LAUNA"),
            t(2004, "Plasma Rifle", .weapons, 20, "PLASA"),
            t(2006, "BFG 9000", .weapons, 20, "BFUGA"),

            t(2007, "Clip", .ammo, 20, "CLIPA"),
            t(2048, "Box of Bullets", .ammo, 20, "AMMOA"),
            t(2008, "Shells", .ammo, 20, "SHELA"),
            t(2049, "Box of Shells", .ammo, 20, "SBOXA"),
            t(2010, "Rocket", .ammo, 20, "ROCKA"),
            t(2046, "Box of Rockets", .ammo, 20, "BROKA"),
            t(2047, "Energy Cell", .ammo, 20, "CELLA"),
            t(17, "Energy Cell Pack", .ammo, 20, "CELPA"),
            t(8, "Backpack", .ammo, 20, "BPAKA"),

            t(2011, "Stimpack", .health, 20, "STIMA"),
            t(2012, "Medikit", .health, 20, "MEDIA"),
            t(2014, "Health Bonus", .health, 20, "BON1A"),
            t(2015, "Armor Bonus", .health, 20, "BON2A"),
            t(2018, "Green Armor", .health, 20, "ARM1A"),
            t(2019, "Blue Armor", .health, 20, "ARM2A"),

            t(2013, "Soulsphere", .powerups, 20, "SOULA"),
            t(83, "Megasphere", .powerups, 20, "MEGAA", d2: true),
            t(2022, "Invulnerability", .powerups, 20, "PINVA"),
            t(2023, "Berserk", .powerups, 20, "PSTRA"),
            t(2024, "Partial Invisibility", .powerups, 20, "PINSA"),
            t(2025, "Radiation Suit", .powerups, 20, "SUITA"),
            t(2026, "Computer Area Map", .powerups, 20, "PMAPA"),
            t(2045, "Light Amp Goggles", .powerups, 20, "PVISA"),

            t(5, "Blue Keycard", .keys, 20, "BKEYA"),
            t(6, "Yellow Keycard", .keys, 20, "YKEYA"),
            t(13, "Red Keycard", .keys, 20, "RKEYA"),
            t(40, "Blue Skull Key", .keys, 20, "BSKUA"),
            t(39, "Yellow Skull Key", .keys, 20, "YSKUA"),
            t(38, "Red Skull Key", .keys, 20, "RSKUA"),

            t(2035, "Barrel", .obstacles, 10, "BAR1A"),
            t(48, "Tall Techno Column", .obstacles, 16, "ELECA"),
            t(30, "Tall Green Pillar", .obstacles, 16, "COL1A"),
            t(32, "Tall Red Pillar", .obstacles, 16, "COL3A"),
            t(31, "Short Green Pillar", .obstacles, 16, "COL2A"),
            t(33, "Short Red Pillar", .obstacles, 16, "COL4A"),
            t(36, "Green Pillar with Heart", .obstacles, 16, "COL5A"),
            t(37, "Red Pillar with Skull", .obstacles, 16, "COL6A"),
            t(47, "Brown Stump", .obstacles, 16, "SMITA"),
            t(43, "Burnt Tree", .obstacles, 16, "TRE1A"),
            t(54, "Large Brown Tree", .obstacles, 32, "TRE2A"),
            t(41, "Evil Eye", .obstacles, 16, "CEYEA"),
            t(42, "Floating Skull Rock", .obstacles, 16, "FSKUA"),
            t(25, "Impaled Human", .obstacles, 16, "POL1A"),
            t(26, "Twitching Impaled Human", .obstacles, 16, "POL6A"),
            t(27, "Skull on a Pole", .obstacles, 16, "POL4A"),
            t(28, "Skull Shish Kebab", .obstacles, 16, "POL2A"),
            t(29, "Pile of Skulls & Candles", .obstacles, 16, "POL3A"),

            t(44, "Tall Blue Firestick", .lights, 16, "TBLUA"),
            t(45, "Tall Green Firestick", .lights, 16, "TGRNA"),
            t(46, "Tall Red Firestick", .lights, 16, "TREDA"),
            t(55, "Short Blue Firestick", .lights, 16, "SMBTA"),
            t(56, "Short Green Firestick", .lights, 16, "SMGTA"),
            t(57, "Short Red Firestick", .lights, 16, "SMRTA"),
            t(34, "Candle", .lights, 16, "CANDA"),
            t(35, "Candelabra", .lights, 16, "CBRAA"),
            t(2028, "Floor Lamp", .lights, 16, "COLUA"),
            t(85, "Tall Techno Floor Lamp", .lights, 16, "TLMPA", d2: true),
            t(86, "Short Techno Floor Lamp", .lights, 16, "TLP2A", d2: true),
            t(70, "Burning Barrel", .lights, 16, "FCANA", d2: true),

            t(49, "Hanging Victim, Twitching", .decoration, 16, "GOR1A"),
            t(50, "Hanging Victim, Arms Out", .decoration, 16, "GOR2A"),
            t(51, "Hanging Victim, One-legged", .decoration, 16, "GOR3A"),
            t(52, "Hanging Pair of Legs", .decoration, 16, "GOR4A"),
            t(53, "Hanging Leg", .decoration, 16, "GOR5A"),
            t(59, "Hanging Victim, Arms Out (NB)", .decoration, 16, "GOR2A"),
            t(60, "Hanging Pair of Legs (NB)", .decoration, 16, "GOR4A"),
            t(61, "Hanging Victim, One-legged (NB)", .decoration, 16, "GOR3A"),
            t(62, "Hanging Leg (NB)", .decoration, 16, "GOR5A"),
            t(63, "Hanging Victim, Twitching (NB)", .decoration, 16, "GOR1A"),
            t(73, "Hanging Victim, Guts Removed", .decoration, 16, "HDB1A", d2: true),
            t(74, "Hanging Victim, Guts & Brain", .decoration, 16, "HDB2A", d2: true),
            t(75, "Hanging Torso, Looking Down", .decoration, 16, "HDB3A", d2: true),
            t(76, "Hanging Torso, Open Skull", .decoration, 16, "HDB4A", d2: true),
            t(77, "Hanging Torso, Looking Up", .decoration, 16, "HDB5A", d2: true),
            t(78, "Hanging Torso, Brain Removed", .decoration, 16, "HDB6A", d2: true),
            t(10, "Bloody Mess", .decoration, 16, "PLAYW"),
            t(12, "Bloody Mess 2", .decoration, 16, "PLAYW"),
            t(15, "Dead Player", .decoration, 16, "PLAYN"),
            t(18, "Dead Zombieman", .decoration, 16, "POSSL"),
            t(19, "Dead Shotgun Guy", .decoration, 16, "SPOSL"),
            t(20, "Dead Imp", .decoration, 16, "TROOM"),
            t(21, "Dead Demon", .decoration, 16, "SARGN"),
            t(22, "Dead Cacodemon", .decoration, 16, "HEADL"),
            t(23, "Dead Lost Soul", .decoration, 16, nil),
            t(24, "Pool of Blood & Guts", .decoration, 16, "POL5A"),
            t(79, "Pool of Blood", .decoration, 16, "POB1A", d2: true),
            t(80, "Pool of Blood 2", .decoration, 16, "POB2A", d2: true),
            t(81, "Pool of Brains", .decoration, 16, "BRS1A", d2: true),
        ]
    }()

    public static let thingsByType: [Int: ThingDef] = Dictionary(uniqueKeysWithValues: things.map { ($0.type, $0) })

    public static func thing(_ type: Int) -> ThingDef {
        thingsByType[type] ?? ThingDef(type: type, name: "Unknown (\(type))", category: .other, radius: 16, sprite: nil, doom2Only: false)
    }

    public static let lineSpecials: [LineSpecialDef] = {
        let raw: [(Int, String, String, String)] = [
            (0, "--", "None", "None"),
            (1, "DR", "Door Open Wait Close (Monsters)", "Door"),
            (2, "W1", "Door Open Stay", "Door"),
            (3, "W1", "Door Close", "Door"),
            (4, "W1", "Door Open Wait Close", "Door"),
            (5, "W1", "Floor Raise to Lowest Ceiling", "Floor"),
            (6, "W1", "Crusher Start Fast", "Crusher"),
            (7, "S1", "Stairs Raise 8", "Stairs"),
            (8, "W1", "Stairs Raise 8", "Stairs"),
            (9, "S1", "Donut", "Floor"),
            (10, "W1", "Lift Lower Wait Raise", "Lift"),
            (11, "S1", "Exit Level", "Exit"),
            (12, "W1", "Light to Brightest Neighbor", "Light"),
            (13, "W1", "Light to 255", "Light"),
            (14, "S1", "Floor Raise 32 Change Texture", "Floor"),
            (15, "S1", "Floor Raise 24 Change Texture", "Floor"),
            (16, "W1", "Door Close Wait Open", "Door"),
            (17, "W1", "Light Start Blinking", "Light"),
            (18, "S1", "Floor Raise to Next Higher", "Floor"),
            (19, "W1", "Floor Lower to Highest Neighbor", "Floor"),
            (20, "S1", "Floor Raise to Next Higher Change Texture", "Floor"),
            (21, "S1", "Lift Lower Wait Raise", "Lift"),
            (22, "W1", "Floor Raise to Next Higher Change Texture", "Floor"),
            (23, "S1", "Floor Lower to Lowest", "Floor"),
            (24, "G1", "Floor Raise to Lowest Ceiling", "Floor"),
            (25, "W1", "Crusher Start Slow", "Crusher"),
            (26, "DR", "Door Open Wait Close (Blue Key)", "Door"),
            (27, "DR", "Door Open Wait Close (Yellow Key)", "Door"),
            (28, "DR", "Door Open Wait Close (Red Key)", "Door"),
            (29, "S1", "Door Open Wait Close", "Door"),
            (30, "W1", "Floor Raise by Shortest Lower Texture", "Floor"),
            (31, "D1", "Door Open Stay", "Door"),
            (32, "D1", "Door Open Stay (Blue Key)", "Door"),
            (33, "D1", "Door Open Stay (Red Key)", "Door"),
            (34, "D1", "Door Open Stay (Yellow Key)", "Door"),
            (35, "W1", "Light to 35", "Light"),
            (36, "W1", "Floor Lower to 8 Above Highest (Fast)", "Floor"),
            (37, "W1", "Floor Lower to Lowest Change Texture", "Floor"),
            (38, "W1", "Floor Lower to Lowest", "Floor"),
            (39, "W1", "Teleport", "Teleport"),
            (40, "W1", "Ceiling Raise to Highest", "Ceiling"),
            (41, "S1", "Ceiling Lower to Floor", "Ceiling"),
            (42, "SR", "Door Close", "Door"),
            (43, "SR", "Ceiling Lower to Floor", "Ceiling"),
            (44, "W1", "Ceiling Lower to 8 Above Floor", "Ceiling"),
            (45, "SR", "Floor Lower to Highest Neighbor", "Floor"),
            (46, "GR", "Door Open Stay", "Door"),
            (47, "G1", "Floor Raise to Next Higher Change Texture", "Floor"),
            (48, "--", "Scroll Texture Left", "Scroll"),
            (49, "S1", "Ceiling Crush and Raise", "Crusher"),
            (50, "S1", "Door Close", "Door"),
            (51, "S1", "Secret Exit", "Exit"),
            (52, "W1", "Exit Level", "Exit"),
            (53, "W1", "Perpetual Lift Start", "Lift"),
            (54, "W1", "Lift Stop", "Lift"),
            (55, "S1", "Floor Raise to 8 Below Ceiling (Crush)", "Floor"),
            (56, "W1", "Floor Raise to 8 Below Ceiling (Crush)", "Floor"),
            (57, "W1", "Crusher Stop", "Crusher"),
            (58, "W1", "Floor Raise 24", "Floor"),
            (59, "W1", "Floor Raise 24 Change Texture", "Floor"),
            (60, "SR", "Floor Lower to Lowest", "Floor"),
            (61, "SR", "Door Open Stay", "Door"),
            (62, "SR", "Lift Lower Wait Raise", "Lift"),
            (63, "SR", "Door Open Wait Close", "Door"),
            (64, "SR", "Floor Raise to Lowest Ceiling", "Floor"),
            (65, "SR", "Floor Raise to 8 Below Ceiling (Crush)", "Floor"),
            (66, "SR", "Floor Raise 24 Change Texture", "Floor"),
            (67, "SR", "Floor Raise 32 Change Texture", "Floor"),
            (68, "SR", "Floor Raise to Next Higher Change Texture", "Floor"),
            (69, "SR", "Floor Raise to Next Higher", "Floor"),
            (70, "SR", "Floor Lower to 8 Above Highest (Fast)", "Floor"),
            (71, "S1", "Floor Lower to 8 Above Highest (Fast)", "Floor"),
            (72, "WR", "Ceiling Lower to 8 Above Floor", "Ceiling"),
            (73, "WR", "Crusher Start Slow", "Crusher"),
            (74, "WR", "Crusher Stop", "Crusher"),
            (75, "WR", "Door Close", "Door"),
            (76, "WR", "Door Close Wait Open", "Door"),
            (77, "WR", "Crusher Start Fast", "Crusher"),
            (79, "WR", "Light to 35", "Light"),
            (80, "WR", "Light to Brightest Neighbor", "Light"),
            (81, "WR", "Light to 255", "Light"),
            (82, "WR", "Floor Lower to Lowest", "Floor"),
            (83, "WR", "Floor Lower to Highest Neighbor", "Floor"),
            (84, "WR", "Floor Lower to Lowest Change Texture", "Floor"),
            (86, "WR", "Door Open Stay", "Door"),
            (87, "WR", "Perpetual Lift Start", "Lift"),
            (88, "WR", "Lift Lower Wait Raise", "Lift"),
            (89, "WR", "Lift Stop", "Lift"),
            (90, "WR", "Door Open Wait Close", "Door"),
            (91, "WR", "Floor Raise to Lowest Ceiling", "Floor"),
            (92, "WR", "Floor Raise 24", "Floor"),
            (93, "WR", "Floor Raise 24 Change Texture", "Floor"),
            (94, "WR", "Floor Raise to 8 Below Ceiling (Crush)", "Floor"),
            (95, "WR", "Floor Raise to Next Higher Change Texture", "Floor"),
            (96, "WR", "Floor Raise by Shortest Lower Texture", "Floor"),
            (97, "WR", "Teleport", "Teleport"),
            (98, "WR", "Floor Lower to 8 Above Highest (Fast)", "Floor"),
            (99, "SR", "Door Open Stay Fast (Blue Key)", "Door"),
            (100, "W1", "Stairs Raise 16 (Turbo)", "Stairs"),
            (101, "S1", "Floor Raise to Lowest Ceiling", "Floor"),
            (102, "S1", "Floor Lower to Highest Neighbor", "Floor"),
            (103, "S1", "Door Open Stay", "Door"),
            (104, "W1", "Light to Darkest Neighbor", "Light"),
            (105, "WR", "Door Open Wait Close (Fast)", "Door"),
            (106, "WR", "Door Open Stay (Fast)", "Door"),
            (107, "WR", "Door Close (Fast)", "Door"),
            (108, "W1", "Door Open Wait Close (Fast)", "Door"),
            (109, "W1", "Door Open Stay (Fast)", "Door"),
            (110, "W1", "Door Close (Fast)", "Door"),
            (111, "S1", "Door Open Wait Close (Fast)", "Door"),
            (112, "S1", "Door Open Stay (Fast)", "Door"),
            (113, "S1", "Door Close (Fast)", "Door"),
            (114, "SR", "Door Open Wait Close (Fast)", "Door"),
            (115, "SR", "Door Open Stay (Fast)", "Door"),
            (116, "SR", "Door Close (Fast)", "Door"),
            (117, "DR", "Door Open Wait Close (Fast)", "Door"),
            (118, "D1", "Door Open Stay (Fast)", "Door"),
            (119, "W1", "Floor Raise to Next Higher", "Floor"),
            (120, "WR", "Lift Lower Wait Raise (Fast)", "Lift"),
            (121, "W1", "Lift Lower Wait Raise (Fast)", "Lift"),
            (122, "S1", "Lift Lower Wait Raise (Fast)", "Lift"),
            (123, "SR", "Lift Lower Wait Raise (Fast)", "Lift"),
            (124, "W1", "Secret Exit", "Exit"),
            (125, "W1", "Teleport (Monsters Only)", "Teleport"),
            (126, "WR", "Teleport (Monsters Only)", "Teleport"),
            (127, "S1", "Stairs Raise 16 (Turbo)", "Stairs"),
            (128, "WR", "Floor Raise to Next Higher", "Floor"),
            (129, "WR", "Floor Raise to Next Higher (Fast)", "Floor"),
            (130, "W1", "Floor Raise to Next Higher (Fast)", "Floor"),
            (131, "S1", "Floor Raise to Next Higher (Fast)", "Floor"),
            (132, "SR", "Floor Raise to Next Higher (Fast)", "Floor"),
            (133, "S1", "Door Open Stay Fast (Blue Key)", "Door"),
            (134, "SR", "Door Open Stay Fast (Red Key)", "Door"),
            (135, "S1", "Door Open Stay Fast (Red Key)", "Door"),
            (136, "SR", "Door Open Stay Fast (Yellow Key)", "Door"),
            (137, "S1", "Door Open Stay Fast (Yellow Key)", "Door"),
            (138, "SR", "Light to 255", "Light"),
            (139, "SR", "Light to 35", "Light"),
            (140, "S1", "Floor Raise by 512", "Floor"),
            (141, "W1", "Crusher Start (Silent)", "Crusher"),
        ]
        return raw.map { LineSpecialDef(id: $0.0, trigger: $0.1, name: $0.2, category: $0.3) }
    }()

    public static let lineSpecialsByID: [Int: LineSpecialDef] = Dictionary(uniqueKeysWithValues: lineSpecials.map { ($0.id, $0) })

    public static func lineSpecial(_ id: Int) -> LineSpecialDef {
        lineSpecialsByID[id] ?? LineSpecialDef(id: id, trigger: "??", name: "Unknown (\(id))", category: "Unknown")
    }

    public static let sectorTypes: [SectorTypeDef] = [
        (0, "Normal"), (1, "Light Blinks (Random)"), (2, "Light Blinks (0.5s)"), (3, "Light Blinks (1s)"),
        (4, "Damage 20% + Light Blinks"), (5, "Damage 10%"), (7, "Damage 5%"), (8, "Light Glows"),
        (9, "Secret"), (10, "Door Closes After 30s"), (11, "Damage 20% + End Level"),
        (12, "Light Blinks (1s, Sync)"), (13, "Light Blinks (0.25s, Sync)"), (14, "Door Opens After 5 min"),
        (16, "Damage 20%"), (17, "Light Flickers"),
    ].map { SectorTypeDef(id: $0.0, name: $0.1) }

    public static func sectorType(_ id: Int) -> SectorTypeDef {
        sectorTypes.first { $0.id == id } ?? SectorTypeDef(id: id, name: "Unknown (\(id))")
    }
}
