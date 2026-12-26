'use strict';

// Coordinates refer to the untrimmed stock drawing. The viewing box includes
// the tallest / deepest conversion, so changing a fitting never reframes it.
// Layers map a donor drawing into this fixed frame, then follow steel seams.
// Two or more polygons let a single operation replace disconnected zones.
const Plates = (() => {
  const layer = (source, transform, ...loops) => ({source, transform, loops});
  const rect = (l,t,r,b) => [l,t,r,t,r,b,l,b];
  const room = (title,x,y,width,note) => ({title,x,y,width,note});
  return {
    shrike: {
      box:[0,0,2172,724], span:[56,2116],
      system:'Shoulder rails', utility:'Dispatch shoes',
      story:'A swept radiator shelters the conversion rails. The clinic cases ride aft beside the captain’s bunk. A second door through the mess opens into the guest cabin.',
      mounts:[
        'The short Horizon booster seats against both shoulders. A feed trunk takes four units from the vault below.',
        'A raised pressure blister fits under the radiator tip. Six units of vault space become a second private berth with its own air return.',
        'Two drop links engage the square shoes. Express cases slide into the drawer from the pier side.',
        'Each shoe carries a small bottle. Separate feeds enter the protected underside of the mail vault.'
      ],
      horizon:layer('a',[1,1,0,0],[862,291,944,291,966,265,1014,255,1014,198,1290,198,1290,349,1242,378,882,378]),
      salon:layer('b',[1,1,0,0],[903,269,959,260,1016,250,1016,219,1264,219,1264,374,903,374]),
      freight:layer('a',[1,1,0,0],[871,594,904,594,904,556,982,556,982,594,1448,594,1448,556,1524,556,1524,594,1552,594,1552,694,871,694]),
      fuel:layer('b',[1,1,-1,0],rect(798,562,1104,673),rect(1340,562,1652,673)),
      deck:layer('deck',[1,1,0,0],[584,375,1564,375,1653,385,1701,431,1834,448,1858,483,1774,537,736,537,719,522,644,522,584,461]),
      rooms:[
        room('Sterile cases',697,446,276,'Numbered locks seal the clinic cases before the courier takes them aboard. The hatch opens on the far side.'),
        room('Captain’s bunk',858,448,260,'A reading light, a shelf of dog-eared paperbacks and a deep drawer for a packed bag.'),
        room('Washroom',987,451,204,'Waste water returns to the recovery loop behind the basin.'),
        room('Mess',1165,454,364,'The table folds away for the stretchers used on clinic calls. The coffee pot has its own restraint.'),
        room('Airlock',1366,451,213,'The boarding step stays above the cargo drawer. The cabin ladder is across the passage.'),
        room('Guest cabin',1504,454,253,'One stock berth forward of the airlock. The Salon adds a second berth up the ladder.'),
        room('Flight deck',1705,457,375,'The pilot can verify a receipt at the right-hand terminal without giving up the controls.')
      ]
    },
    bastion: {
      box:[0,0,2164,752], span:[44,2127],
      system:'Aft load rails', utility:'Keel trunnions',
      story:'A cage lift serves the forward bank. The captain can walk above both loads, all the way to the bridge ladder, without breaking a single buyer’s seal.',
      mounts:[
        'Three compressors share a return manifold on the aft rails. The cold room insulation takes twelve units below.',
        'Four uprights distribute the extra pallet deck across the load rails. Filled or empty, the frame increases the drive’s fuel bill.',
        'Two swinging arms carry a removable tray. The outer doors stay accessible with the tray in place.',
        'Yellow links secure both pressure vessels. A shared copper regulator sits between the two tanks.'
      ],
      coldDeck:layer('a',[.988,1,0,0],rect(476,80,991,238)),
      highBay:layer('b',[.99,1,0,0],rect(369,40,993,238)),
      freight:layer('a',[.987,1,1,0],[776,610,794,610,794,568,870,568,870,610,1436,610,1436,568,1512,568,1512,730,776,730]),
      fuel:layer('b',[.986,1,2,0],rect(739,566,1539,727)),
      deck:layer('deck',[.984,1,2,-3],[935,312,973,307,1851,307,1851,399,1704,409,1704,514,1655,554,956,554,956,400,935,360],rect(1410,154,1601,229)),
      rooms:[
        room('Cage lift',1043,468,277,'Two gates, one for each pallet level. A load can change decks without crossing the crew passage.'),
        room('Watch bunk',1021,343,208,'A spring-mounted bunk over the lift room. A warning light wakes the captain before the doors cycle.'),
        room('Mess',1231,344,356,'The galley and a bolted table face the inspection walk. The tall lockers next door hold suits and spare filters.'),
        room('Forward bank',1353,465,421,'Each row has its own seals. Unlock the Ceres consignment and leave the Vesta pallets latched.'),
        room('Washroom',1492,344,187,'The wet locker is on the clean side of the airlock. Its pressure door keeps grit out of the galley.'),
        room('Airlock',1712,349,294,'Gloves, helmets and the first aid tin are in reach of the boarding step.'),
        room('Bridge',1501,193,265,'The wheelhouse stands clear of the forward hatch. A duplicate lift panel shows which doors are sealed.')
      ]
    },
    albatross: {
      box:[0,0,2172,724], span:[36,2127],
      system:'Observation terrace', utility:'Vault keel',
      story:'Two long spars carry the drives away from the sleeping deck. Locked dispatch cases travel below the mess. The terrace takes either a sail cradle or a private gallery.',
      mounts:[
        'Two pivot blocks feed sail loads into the terrace beams. The foil folds between the spars before the ship enters port.',
        'The Salon connects the two guest cabins to a private gallery. Its lift replaces six units in the vault. The ship still carries two guests.',
        'Each hanger bears a sealed dispatch pannier. The join between them clears the boarding step.',
        'Double feed lines run forward from the belly tanks inside the fairing. Collar clamps transfer the load to both hanger shoes.'
      ],
      sunfoil:layer('a',[.989,1,1,0],[852,117,1359,117,1359,311,1326,336,1326,396,852,396]),
      salon:layer('b',[1,1,0,0],[818,204,1342,204,1342,395,862,395,818,373]),
      freight:layer('a',[.98,1,14,0],[932,573,1035,573,1035,547,1117,547,1117,573,1515,573,1515,547,1597,547,1597,573,1700,573,1700,695,932,695]),
      fuel:layer('b',[1,1,0,0],[869,570,1035,570,1035,548,1117,548,1117,570,1515,570,1515,548,1597,548,1597,570,1704,570,1704,698,869,698]),
      deck:layer('deck',[1,.85,0,56],[722,425,1255,425,1279,405,1354,405,1371,425,1557,425,1686,458,1686,506,1644,519,1526,519,1503,541,767,541,722,515]),
      rooms:[
        room('Mess',821,461,268,'A fruit bowl, two plants and the only table aboard big enough to unfold a chart.'),
        room('Galley',954,460,214,'An induction plate and two deep lockers carry a month’s provisions for three.'),
        room('Dispatch vault',878,514,270,'The buyer keeps the second key. Each case stays locked until its destination clears the seal.'),
        room('Guest berths',1139,461,322,'Two single cabins share the forward ladder to the terrace. Both keep their privacy on a charter.'),
        room('Stores',1165,514,258,'Water recovery sits between the vault and the dry stores. A floor hatch leads up to the airlock.'),
        room('Captain’s cabin',1431,460,224,'A short walk from the pilot’s chair. The washroom is one level down.'),
        room('Flight deck',1573,463,246,'The navigator’s display can follow a moving target for weeks while the captain sleeps.')
      ]
    },
    vesper: {
      box:[0,0,2172,760], span:[63,2116],
      system:'Copper service bay', utility:'Twin keel shoes',
      story:'The fin carries waste heat over the aft drive. A short companionway joins the two watch bunks and the forward guest cabin. The freight vault runs behind the living deck.',
      mounts:[
        'Three ceramic rails replace the shutters inside the bronze frame. The return loop runs up the base of the radiator.',
        'Two range bottles sit behind the frame, strapped to the drive bulkhead on either side of the feed.',
        'The outside yokes engage both keel shoes. Each pannier opens away from the center latch.',
        'The two bands lock directly under the shoes. The forward coupling feeds the protected line inside the keel.'
      ],
      dart:layer('a',[1,1,0,0],rect(428,416,704,527)),
      longwing:layer('b',[1,1,0,0],rect(428,416,704,527)),
      freight:layer('a',[1,1,0,0],[910,598,972,598,972,559,1059,559,1059,588,1497,588,1497,559,1580,559,1580,598,1630,598,1630,724,910,724]),
      fuel:layer('b',[1,1,0,0],[815,596,974,596,974,559,1059,559,1059,588,1497,588,1497,559,1580,559,1580,596,1694,596,1694,724,815,724]),
      deck:layer('deck',[.986,1,11,0],[717,411,737,395,1230,395,1250,365,1340,365,1362,393,1685,394,1757,407,1952,459,1910,538,1790,549,733,547,717,529]),
      rooms:[
        room('Watch bunks',813,470,290,'Two bunks share a locker wall. A single captain can keep the upper berth folded and use the space for stores.'),
        room('Washroom',965,472,208,'A closed water loop and a narrow wet locker keep the forward aisle dry.'),
        room('Mess',1139,470,338,'Both watchkeepers can eat at the folding table. The service hatch behind the galley opens to the freight vault.'),
        room('Airlock',1328,470,238,'Crew and passenger board above the keel. Neither pannier obstructs the pressure door.'),
        room('Guest cabin',1497,472,282,'A private berth for one passenger with a reading lamp and a locker against the forward bulkhead.'),
        room('Flight deck',1750,476,384,'The pilot sits under the shallow bow glazing. The aisle returns along the far wall to the airlock.')
      ]
    },
    pipit: {
      box:[0,0,1942,820], span:[38,1889],
      system:'Fork roots', utility:'Cabin keel',
      story:'The pressure cabin runs from the wing roots to the pilot’s chair. Stacked bunks and a folding table leave the aisle clear for the captain and a passenger.',
      mounts:[
        'The Dart bells flare into the open fork. Each couples to the drive ahead of the copper band.',
        'A pair of Longwing cells wraps around the roots of the fork. Both fins remain exposed.',
        'The red express case locks into two yokes below the boarding step.',
        'A protected feed runs from the auxiliary bottle into the center of the keel.'
      ],
      // Both forks move as one refit. The trusses on the inside stay exposed.
      dart:layer('a',[.9994,.9992,-1,.5],
        [101,234,366,234,421,249,581,249,586,380,506,418,466,435,105,435],
        [96,464,456,464,565,508,585,528,584,666,361,666,282,690,96,690]),
      longwing:layer('b',[.998,.998,.6,.9],
        [528,180,951,180,949,347,903,376,804,386,710,419,607,424,530,374],
        [515,501,709,501,731,516,810,594,884,604,884,628,824,637,775,678,707,728,528,728]),
      freight:layer('a',[.9994,.9992,-1,.5],[778,682,827,640,895,632,897,596,989,596,1020,611,1411,611,1434,597,1520,597,1527,611,1620,611,1620,810,778,810]),
      fuel:layer('b',[.998,.998,.6,.9],[868,681,893,650,898,599,1520,599,1552,655,1552,804,868,804]),
      deck:[
        layer('deck',[.798,1,216,.3],[713,421,806,390,892,386,904,375,1080,375,1080,591,810,591,731,512,713,501]),
        layer('deck',[.9988,1,.4,.3],[1080,375,1452,375,1711,441,1829,567,1748,574,1704,591,1080,591])
      ],
      rooms:[
        room('Bunks',850,497,495,'The captain and passenger sleep in stacked bunks. A curtain closes off the alcove at the wing roots.'),
        room('Wet room',993,491,445,'A shower, toilet and basin share the space between the bunks and entry lockers.'),
        room('Airlock',1148,490,474,'The boarding step sits directly over the clear space between the two keel sockets.'),
        room('Mess',1370,490,510,'The table folds against the galley. A bench on each side leaves space for two to eat.'),
        room('Cockpit',1660,514,564,'Amber glazing follows the bevel of the nose. The pilot can step straight through from the mess.')
      ]
    },

    swift: {
      box:[-24,8,2176,762], span:[49,2121],
      system:'Near nacelle', utility:'Dispatch rail',
      story:'The courier keeps the mail vault behind the living quarters. The captain and one passenger have separate sleeping spaces.',
      mounts:[
        'Dart opens the nacelle into a double bank of copper vanes behind a paired expansion bell.',
        'The Longwing fairing sits on the wing shelf. Two short lines feed the copper coupling below.',
        'Three individually locked dispatch cases slide into a single rail below the pressure deck.',
        'Two short tanks meet in a central brace. The rear connection runs up behind the lock.'
      ],
      dart:layer('a',[1.0024,.9983,-4,.9],[0,343,193,343,265,374,622,384,675,411,755,418,807,473,791,566,765,617,417,641,0,641]),
      longwing:layer('b',[.993,.9896,2.7,18.5],[154,298,269,216,549,216,745,297,834,391,855,459,769,521,695,429,180,428]),
      freight:layer('a',[1.0024,.9983,-4,.9],rect(925,579,1764,738)),
      fuel:layer('b',[.993,.9896,2.7,18.5],rect(950,577,1655,742)),
      // The engine sits in front of the far end of the secure vault.
      deck:layer('deck',[.84,.968,261,1],
        [836,402,867,348,1617,341,1756,377,1970,504,1971,538,1838,550,860,550,855,500,889,457]),
      rooms:[
        room('Mail vault',909,449,398,'Individual dispatch drawers sit behind the drive fairing, isolated from passenger access.'),
        room('Aft cabin',1035,451,472,'The captain sleeps aft of the washroom, within reach of the secure lockers.'),
        room('Airlock',1218,452,505,'A wet cell and the lock share a service wall. The aisle passes behind the lock.'),
        room('Guest cabin',1368,451,445,'The passenger has a private berth with a reading lamp and storage above the bed.'),
        room('Galley',1556,454,495,'A small hotplate and a hinged table share the forward end of the pressure cabin.'),
        room('Flight deck',1800,460,560,'The low, sloped bow gives the pilot a direct view over the nose.')
      ]
    },

    cicada: {
      box:[5,-16,1863,853], span:[86,1796],
      system:'Aft structure', utility:'Locker sling',
      story:'The captain lives over a pair of projecting cargo lockers. The upper hatch stays free for the crane and the lower rail runs behind both lockers.',
      mounts:[
        'Two pallet cubes pin into the aft roof rails, leaving a clear lift over the original hatch.',
        'The twin drive bells share a copper exchanger and a short bank of fins above the casing.',
        'Angled ties suspend a shallow drawer frame below the original lockers.',
        'Two outriggers carry a shielded bottle below the lockers. The feed enters the aft socket.'
      ],
      stacker:layer('a',[.9991,.9961,1.3,1.2],[342,16,950,8,950,220,864,275,363,266]),
      relay:layer('b',[1.0021,1.0023,-3.1,-.9],[15,49,478,49,482,210,398,276,373,343,373,519,400,550,402,665,21,665]),
      freight:layer('a',[.9991,.9961,1.3,1.2],[408,602,525,602,592,681,1234,681,1305,630,1510,630,1510,837,405,837]),
      fuel:layer('b',[1.0021,1.0023,-3.1,-.9],[428,602,537,602,590,680,1222,680,1294,640,1518,630,1518,834,428,834]),
      deck:layer('deck',[1,.97,0,6],[377,344,403,279,1007,279,1368,290,1475,325,1554,366,1605,432,1579,537,1292,537,1224,502,988,497,980,510,872,510,854,493,581,492,550,519,377,517]),
      rooms:[
        room('Bed',525,403,509,'The berth backs onto a soundproof machinery wall. A shelf above the bed holds books and a ship in a bottle.'),
        room('Wet room',770,397,448,'A shower and a basin fit into the gap between the bed and the entry.'),
        room('Airlock',945,400,475,'The transfer threshold sits between the two outboard lockers, directly below the roof hatch.'),
        room('Galley',1163,409,485,'The stove sits across the aisle from the table. The bench cushions lift for access to the locker latches.'),
        room('Pilot',1453,428,523,'The cockpit sits just aft of the thick, blunt prow, beyond the mess shelves.')
      ]
    },

    mule: {
      box:[-16,19,2049,781], span:[54,1989],
      system:'Stern deck', utility:'Load beam',
      story:'The upper deck runs the length of the two freight bays. The forward chair drops one step below the table to give the pilot a view under the slope of the bow.',
      mounts:[
        'A single pallet sits low on the aft deck. Its corner blocks line up with the posts of the rear bay.',
        'Both drive jackets feed the same exchange loop. A bank of tall vents rises over the aft shoulder.',
        'A long triangular frame holds two short cases. Uprights take their weight into both freight bays.',
        'The reserve cylinder sits on a deep runner below both main cassettes. The aft pipe stays behind the support.'
      ],
      stacker:layer('a',[.9996,.997,0,.5],[314,133,759,133,759,259,698,264,611,343,312,347]),
      relay:layer('b',[1.0007,1.0015,-2.3,-1.3],[0,36,484,36,485,216,365,300,364,394,390,453,384,576,359,644,0,644]),
      freight:layer('a',[.9996,.997,0,.5],rect(555,590,1453,768)),
      fuel:layer('b',[1.0007,1.0015,-2.3,-1.3],rect(444,590,1537,758)),
      deck:layer('deck',[.9993,.998,0,0],[619,346,706,270,777,270,826,229,1126,219,1250,231,1377,257,1431,252,1543,273,1702,329,1752,363,1704,452,1561,444,1473,398,717,393,642,361]),
      rooms:[
        room('Berth',785,330,373,'The tapered end of the living deck holds a single recessed bunk. The wet room is one step away.'),
        room('Lock',1036,318,406,'The pressure door opens to the working deck. The tool chest beside it holds the pallet keys.'),
        room('Mess',1316,329,440,'When the kettle is stowed, the worktop and table double as a desk for the manifest.'),
        room('Pilot',1610,365,431,'A short step down from the end of the mess takes the captain to the flight controls.')
      ]
    },

    caravel: {
      box:[0,4,2178,762], span:[53,2126],
      system:'Aft frame', utility:'Freight keel',
      story:'The watch house sits on three levels ahead of the cargo grid. The captain can reach the galley and berth without crossing the loading deck.',
      mounts:[
        'A bridge spanning the first two posts takes a pair of half-size pallets above the aft bay.',
        'Copper loops connect all three drives to a single bank of exchange fins above the stack.',
        'Three braced drawers hang below the six standard bays on two pinned links.',
        'The front and rear fuel bottles share an isolation valve at the middle of the cradle.'
      ],
      stacker:layer('a',[.9814,1.0014,1.2,0],[369,39,879,39,878,236,794,271,716,299,399,296]),
      relay:layer('b',[.997,.9983,1.3,.8],[5,23,571,23,570,207,464,237,396,272,396,574,351,637,4,638]),
      freight:layer('a',[.9814,1.0014,1.2,0],rect(530,597,1334,745)),
      fuel:layer('b',[.997,.9983,1.3,.8],rect(497,582,1362,747)),
      deck:layer('deck',[.9686,.9668,.6,1],[1376,433,1387,290,1456,260,1462,182,1515,154,1659,154,1697,189,1724,246,1796,267,1849,363,1940,428,2048,488,2008,520,1630,568,1576,581,1383,581]),
      rooms:[
        room('Bridge',1583,218,400,'The watch station rises above both cargo decks. The catwalk follows the outside of the bridge.'),
        room('Airlock',1468,341,359,'The ladder joins the bridge, transfer lock and mess on the sheltered side of the island.'),
        room('Cabin',1671,344,402,'The bunk and wet room are on the same level as the boarding lock.'),
        room('Lower mess',1574,487,400,'The dining booth sits beside the stores. Provisions come straight down the ladder from the lock.'),
        room('Workshop',1831,478,466,'A galley and small repair bench fit in the taper of the bow, away from the cargo doors.')
      ]
    },

    petrel: {
      box:[0,52,2080,785], span:[40,2037],
      system:'Service deck', utility:'Lounge keel',
      story:'A raised wheelhouse looks over a three-pane observation lounge. The guest has a private cabin aft. The captain sleeps in the forepeak beside the galley.',
      mounts:[
        'Six fins step down toward the wheelhouse. The return pipes enter the upper drive housing.',
        'Two insulated bottles lie flat across the aft step. A manifold below the near one feeds the drive.',
        'Short pivot links secure the expedition locker below the lounge. The folded ladder stows beside its doors.',
        'Two broad straps secure the trim tank inboard of the keel sockets. A skid runs below the tank.'
      ],
      rime:layer('a',[.9934,1.0045,1.1,-1.8],[311,136,425,69,977,69,974,265,795,265,751,279,459,279,320,214]),
      hadal:layer('b',[.9918,.9985,0,0],[94,143,222,74,966,74,963,257,770,266,691,300,446,307,319,304,109,266]),
      freight:layer('a',[.9934,1.0045,1.1,-1.8],rect(673,584,1463,775)),
      fuel:layer('b',[.9918,.9985,0,0],rect(691,581,1446,761)),
      deck:layer('deck',[.9895,.9983,-1.5,-2.5],[349,392,384,342,861,342,905,325,986,325,1035,344,1100,344,1212,269,1282,266,1319,207,1553,207,1627,281,1629,337,1822,382,1869,420,1822,511,1667,554,417,554,363,518]),
      rooms:[
        room('Guest cabin',524,452,486,'The passenger gets a deep single bed, a reading light and a shelf for books, with a private shower next door.'),
        room('Wet room',767,448,428,'The shower and basin share one drain pan, separated from the sleeping space by a pressure partition.'),
        room('Lounge',1260,448,559,'The table is large enough to spread out a chart. The three windows face away from the drive stack.'),
        room('Wheelhouse',1466,268,442,'A ladder beside the galley goes up to the wheelhouse, giving the pilot a clear sightline over the bow.'),
        room('Forepeak',1692,448,456,'The captain’s single berth fits ahead of the galley, close to the ladder for a night watch.')
      ]
    },

    tern: {
      box:[0,0,2140,820], span:[51,2093],
      system:'Aft pad', utility:'Keel',
      story:'Four berths for local passengers sit aft of the airlock. The captain has a folding berth on the far wall. The benches double as seats for departure.',
      mounts:[
        'A bank of raked fins dumps heat from the aft manifold. The two return pipes run down behind the engine cover.',
        'Two insulated cells share a cradle above the drive roots. The rear windows stay clear.',
        'Two removable cassettes ride in a common sling below the boarding step.',
        'The green auxiliary bottle fits between the two keel locks, above a shallow crash bar.'
      ],
      rooms:[
        room('Bunks',578,403,680,'Two pairs of guest bunks have individual reading lights and curtains. The captain sleeps opposite.'),
        room('Washroom',855,406,500,'The shower, basin and toilet share one sealed room beside the bunks.'),
        room('Airlock',1032,414,610,'The aisle on the far side of the lock connects the two cabins. Bags go in the shelves beside it.'),
        room('Mess',1404,401,705,'Two benches face a bolted table. All four guests can sit here on the way to orbit.'),
        room('Cockpit',1756,422,620,'The pilot steps through a pressure door directly from the mess.')
      ]
    },

    manta: {
      box:[-8,-27,2184,732], span:[38,2133],
      system:'Upper boom', utility:'Gallery sill',
      story:'Eight travelers share the observation lounge. Four bunks face the four shown here, across a central aisle. The captain sleeps beside the cockpit.',
      mounts:[
        'A row of swept radiators takes heat off the upper boom without bridging the gap between the drives.',
        'The twin reserve cells follow the far boom all the way to the root, leaving the round boarding collar clear.',
        'The stepped keel holds two recessed baggage cassettes directly below the gallery.',
        'Two steel bands anchor the long, tapered trim tank at the bends in the sill.'
      ],
      rime:layer('a',[1,.9973,0,0],[144,-5,1066,-5,1066,250,964,260,822,226,714,226,495,193,391,186,349,233,305,223,290,158,150,148]),
      hadal:layer('b',[.9935,.9976,1.7,.4],[168,-5,1144,-5,1144,212,1119,250,961,253,856,249,779,267,490,244,452,206,375,166,216,148]),
      freight:layer('a',[1,.9973,0,0],[823,502,1057,513,1193,520,1452,530,1664,525,1717,582,1717,686,823,686]),
      fuel:layer('b',[.9935,.9976,1.7,.4],[735,521,944,503,1200,527,1435,522,1522,516,1677,534,1792,558,1792,717,735,717]),
      deck:layer('deck',[.969,.943,0,9],[720,378,755,350,1103,357,1168,331,1220,356,1608,371,1829,412,1902,476,1852,521,1745,524,1212,520,841,506,778,506,721,465]),
      rooms:[
        room('Sleeper',871,444,467,'Four curtained berths face four more across the aisle. Small drawers under each pair keep bags off the floor.'),
        room('Washroom',1033,444,345,'The wet cell sits between the sleepers and the vestibule. A second cell faces it across the aisle.'),
        room('Boarding',1164,432,423,'The ladder leads up to the round dorsal collar. Lockers separate it from the galley.'),
        room('Lounge',1404,452,540,'A wraparound seat and two tables follow the observation windows. The galley lines the far wall.'),
        room('Flight deck',1716,456,481,'The captain’s berth is just behind the pilot’s chair, beyond the passenger lounge.')
      ]
    },

    skiff: {
      box:[30,-45,2102,781], span:[76,2054],
      system:'Chiller shelf', utility:'Cold frame',
      story:'The captain can check a sample at the bench beside the door. The large insulated cylinder stays sealed below the living quarters.',
      mounts:[
        'Staggered rows of fins sit directly on top of the chiller. Short returns enter the condenser housing.',
        'Twin range cells sit on braces above the aft heat exchanger with a clear path to the grille.',
        'A pair of olive drawers sits in a triangular frame directly below the two main cold-store clamps.',
        'A long trim tank runs parallel to the cold store. A short protected feed enters the forward socket.'
      ],
      rime:layer('a',[.9917,1.0103,.7,-2.8],[196,-20,679,-20,679,201,458,201,404,236,226,236]),
      hadal:layer('b',[.9927,.9957,.8,-2],[130,10,756,10,756,201,459,201,408,256,391,256,346,212,155,212]),
      freight:layer('a',[.9917,1.0103,.7,-2.8],rect(533,579,1544,757)),
      fuel:layer('b',[.9927,.9957,.8,-2],rect(550,581,1517,755)),
      deck:layer('deck',[.998,.859,0,15],[412,262,463,205,985,209,1021,177,1117,177,1167,207,1512,211,1728,273,1703,348,415,348]),
      rooms:[
        room('Berth',547,277,392,'The single bunk sits above the insulated end of the hold. A wet cell separates it from the sample bench.'),
        room('Sample bench',878,278,396,'Use the bench to check a shipment for spoilage without warming the rest of the hold.'),
        room('Airlock',1066,261,396,'The lock opens onto the catwalk above the seals, within reach of both ends of the hold.'),
        room('Galley',1334,278,498,'The cooktop and table share a wall with a small growing shelf. Fresh greens are a perk of the route.'),
        room('Pilot',1619,294,422,'The pilot looks forward over the beveled bow. The cold store ends below the chair.')
      ]
    },

    sounding: {
      box:[0,-41,2014,828], span:[46,1965],
      system:'Service platform', utility:'Bow sockets',
      story:'The forward bulkhead separates the captain from four cell carriers. A ladder connects the two crew decks and the boarding collar overhead.',
      mounts:[
        'The enlarged heat exchanger sits at the far end of the service walk. Its return lines descend behind the rail.',
        'A protective cage holds three reserve bottles on the aft platform, well away from the cargo cells.',
        'Two short links lower the lockbox beneath the bow, forward of the last sphere.',
        'The twin trim tanks sit inside a crash frame bolted to both sockets below the boarding lock.'
      ],
      rime:layer('a',[1,1,-.4,.1],[20,-20,546,-20,546,162,474,269,396,314,337,302,296,280,52,280]),
      hadal:layer('b',[.9992,.9963,-.3,1.8],[71,30,376,30,424,166,414,302,332,303,255,275,68,275]),
      freight:layer('a',[1,1,-.4,.1],rect(1285,609,1764,806)),
      fuel:layer('b',[.9992,.9963,-.3,1.8],rect(1301,604,1711,800)),
      deck:layer('deck',[.9929,.999,0,-4],[1283,378,1312,333,1373,307,1482,307,1518,327,1692,325,1740,355,1790,411,1843,416,1920,519,1870,561,1772,581,1284,581]),
      rooms:[
        room('Bunk',1383,390,407,'The berth is just forward of the shield bulkhead. The wet locker sits between the bed and ladder.'),
        room('Bridge',1694,392,401,'The upper watch station is level with the berth. The collar above the ladder takes the docking load.'),
        room('Suit lock',1374,514,365,'A turnout suit and a spare hang beside the lower lock, at the sheltered end of the service walk.'),
        room('Mess',1683,515,551,'Dry stores fill the bow. The stove and worktop stay accessible when the table is set.')
      ]
    },

    narwhal: {
      box:[-24,0,2065,775], span:[14,2026],
      system:'Drive shelf', utility:'Keel shoes',
      story:'A warm passage links the lock to the helm. Separate methane and helium lines run outside the pressure bulkhead.',
      mounts:[
        'Five folding plates draw heat from the drives. The copper returns drop into the service box behind the access steps.',
        'A short rail encloses three drive-feed bottles. The isolators are within reach of the service steps.',
        'A separate freight drawer locks into both keel shoes beneath the passage. The forward door stays clear.',
        'Two trim bottles hang from the pressure frames. The guards protect the feed couplings during berthing.'
      ],
      rime:layer('a',[.983,.98,0,0],[95,19,485,19,502,223,432,269,333,268,336,237,95,212]),
      hadal:layer('b',[.975,.98,0,-8],[95,12,450,12,459,220,396,255,341,232,97,217]),
      freight:layer('a',[.989,.99,-4,-5],rect(1345,554,1759,743)),
      fuel:layer('b',[.97,.976,-4,-11],rect(1376,554,1726,743)),
      deck:layer('deck',[.979,.965,25,2],[1340,440,1357,395,1401,365,1524,365,1578,384,1742,389,1809,439,1873,480,1913,500,1900,530,1340,530]),
      rooms:[
        room('Sleeper',1433,420,284,'The bunk lies directly over the suit locker. A folding spare sleeper and the water store are on the far wall.'),
        room('Lock',1417,495,239,'A short isolation vestibule separates the main line from the heated passage. The wet locker drains into the recovery plant.'),
        room('Mess',1631,480,304,'Two people can share the table when a surveyor comes aboard in port. Deep lockers hold eight months of food.'),
        room('Watch chair',1821,488,275,'From the long forward wedge the captain can see both the intake pressure and the closing speed of the jetty.')
      ]
    },

    leviathan: {
      box:[-25,-52,2050,826], span:[15,2016],
      system:'Machinery deck', utility:'Forward sill',
      story:'Five vacuum cassettes hang from the transfer deck. A sealed stair links the bunks, galley and helm clear of the cold lines.',
      mounts:[
        'The condenser spans the stern platform. Copper returns loop around the last hinge, leaving the inspection rail open.',
        'Six insulated bottles sit inside a captive frame above the drive. A cutout in the rail gives access to every valve.',
        'A long cargo drawer hangs from the last two cross-frames. Both locks sit below the cassette doors.',
        'A steel cradle carries two large trim vessels. The keel takes the load while the forward transfer head stays free.'
      ],
      rime:layer('a',[.98,.98,1,-6],[32,-24,450,-24,448,133,382,163,353,199,153,185,34,181]),
      hadal:layer('b',[.98,.99,-4,-2],[30,-18,437,-18,437,137,376,174,344,194,67,179,30,170]),
      freight:layer('a',[.98,1,1,-4],rect(1070,603,1550,794)),
      fuel:layer('b',[.973,.994,10,-1],rect(1118,603,1530,783)),
      deck:layer('deck',[.98,.98,4,0],[1591,279,1645,229,1694,183,1780,183,1824,202,1862,217,1877,250,1877,319,1943,405,1900,460,1890,514,1591,514]),
      rooms:[
        room('Suit lock',1656,449,253,'The ladder starts beside the inspection lock. A returning captain can shed an iced suit before entering the living space.'),
        room('Mess',1745,338,379,'The galley and its bench share a deck with a year’s sealed provisions and the water recovery circuit.'),
        room('Sleeping room',1785,449,294,'A sliding bulkhead screens the two bunks and wet head. The lower bunk sits on a vibration isolator.'),
        room('Wheelhouse',1813,232,317,'A recessed helm overlooks the transfer link. Local controllers maintain line pressure during the short climb to the bridge.')
      ]
    },

    yoke: {
      box:[0,-88,1922,829], span:[48,1869],
      system:'Aft tower', utility:'Forward overhang',
      story:'The captain lives above the forward winch. Both ends of the ship can take equipment without anything crossing the open sling.',
      mounts:[
        'The aft tower carries the exchanger directly over the engines. Heavy braces take its weight into the pier.',
        'The spare pods ride on a railed platform over the drives. A ladder reaches the locks from the truss.',
        'Two pivoting arms drop a parts case outside the forward jaw, clear of the hoist drums.',
        'The short fuel barrel lies under the deck extension, outboard of the lifting frame.'
      ],
      forge:layer('a',[.9989,.9988,-.8,-32.5],[118,-53,611,-53,611,100,509,143,433,205,229,206,138,173]),
      saddle:layer('b',[.9937,.992,2.6,-48.4],[111,-61,600,-61,600,122,443,169,390,200,165,200,97,165]),
      freight:layer('a',[.9989,.9988,-.8,-32.5],rect(1378,445,1780,705)),
      fuel:layer('b',[.9937,.992,2.6,-48.4],rect(1376,444,1797,690)),
      deck:layer('deck',[.9968,.9985,.4,.5],[1252,310,1311,224,1520,214,1543,170,1713,171,1742,247,1802,275,1847,320,1847,384,1796,418,1298,419,1252,377]),
      rooms:[
        room('Berth',1333,314,340,'A bunk tucks under the slope of the forward truss. The shelf keeps loose gear away from the winch.'),
        room('Wet locker',1452,318,333,'A wash stall and hanging work gear sit on the way in from the exposed catwalk.'),
        room('Control cab',1622,219,352,'A short ladder leads to the high perch where the pilot can watch the sling and both jaws.'),
        room('Mess',1720,336,371,'The table and coffee maker fit under the cab. A separate load beam below carries the utility fittings.')
      ]
    },

    gantry: {
      box:[-14,-85,1978,838], span:[38,1926],
      system:'Engine roof', utility:'Forward keel',
      story:'The two hanging skips travel along the orange beam. The forward island holds a pilot station and two decks of working and living space.',
      mounts:[
        'A braced exchanger, service drum and short ladder occupy the platform behind the traveling crane.',
        'A second pair of compact skips sits in a fixed rack on the drive tower. The lifting beam stays free.',
        'Heavy links take a pair of spares boxes under the island, beyond the forward crane stop.',
        'A common valve block joins two bottles inside an orange crash frame under the forward deck.'
      ],
      forge:layer('a',[1.0252,1.0518,-45,-54.1],[60,-75,461,-75,501,150,489,186,363,214,248,213,60,201]),
      saddle:layer('b',[.9974,.9973,.5,1.3],[75,-40,527,-40,518,165,338,244,105,220,71,194]),
      freight:layer('a',[1.027,1.023,-45,-23],rect(1383,651,1715,806)),
      fuel:layer('b',[.9974,.9973,.5,1.3],rect(1346,653,1742,817)),
      deck:layer('deck',[.9987,.9976,.2,1.1],[1333,511,1352,476,1357,378,1466,318,1568,317,1575,253,1745,247,1778,318,1741,348,1825,448,1807,514,1806,580,1731,639,1337,639]),
      rooms:[
        room('Wheelhouse',1653,294,354,'The high cab looks down onto the crane. A separate work station below handles maintenance.'),
        room('Cabin',1452,419,367,'The single bunk lies behind the upper catwalk. A narrow wash station separates it from the work gear.'),
        room('Entry',1670,423,372,'The pilot leaves the coveralls by the door. A ladder drops to the lower deck.'),
        room('Mess',1453,564,349,'Below the bunk, a booth and hotplate occupy the aft end of the day room.'),
        room('Tool room',1681,561,355,'The lower workbench has tool storage on both sides of the ladder and parts bins under the counter.')
      ]
    },

    massif: {
      box:[-16,20,1994,811], span:[24,1959],
      system:'Aft bin frame', utility:'Forward bin frame',
      story:'A ladder runs down the forward tower from the watch station to the workshop. The three ore bins have their own load path through the yellow side beams.',
      mounts:[
        'A return pipe from the lower drive curls into the recovery unit under the aft bin. The yellow beam takes the load.',
        'The two closed ore-spares pods hang from a triangular frame below the aft bin pivots.',
        'The smaller cross-braced parts box hangs from the forward rail. The center span stays free.',
        'Two short clamps tie the auxiliary bottle into the structure beneath the forward bin.'
      ],
      forge:layer('a',[1,1,0,0],[78,450,215,456,349,455,409,437,637,462,741,497,811,533,871,579,871,778,78,778]),
      saddle:layer('b',[1,1,0,0],[292,490,396,431,462,442,670,470,799,505,799,784,292,784]),
      freight:layer('a',[1,1,0,0],[1124,535,1422,555,1470,604,1489,773,1123,773]),
      fuel:layer('b',[1,1,0,0],[1130,538,1435,562,1495,613,1495,746,1130,746]),
      deck:layer('deck',[.9994,.982,.3,7],[1556,523,1586,410,1648,351,1673,347,1678,293,1778,291,1790,335,1826,362,1833,607,1770,681,1558,689]),
      rooms:[
        room('Watch',1724,323,246,'The pilot monitors the three bins from above. The ladder down the bow reaches all four lower levels.'),
        room('Berth',1685,396,302,'The quietest deck is the one directly under the bridge. A reading lamp and bookcase fit above the bunk.'),
        room('Suit lock',1680,477,309,'Wash off the ore dust at the airlock before going up to the sleeping deck.'),
        room('Galley',1671,561,313,'The stove, storage and table take up an entire deck in the narrow forward tower.'),
        room('Workshop',1662,637,327,'The repair bench shares the bottom deck with the air and water plant. Spares can come up through the lower access.')
      ]
    }
  };
})();
