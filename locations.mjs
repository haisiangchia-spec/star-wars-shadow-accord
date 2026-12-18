// Public-facing artwork catalogue. Descriptions describe the visible setting,
// not private adventure objectives, occupants, affiliations, or discoveries.
export const illustrations = Object.freeze({
 l01: ["Adelphi Base", "A New Republic frontier outpost with landing pads, rounded hangars and palm-lined service paths. Pilots and ground crews come and go between assignments."],
 l02: ["Adelphi briefing room", "A practical operations room overlooking the base, furnished with a holographic planning table, chairs and communications equipment."],
 l03: ["Karthos depot", "A weathered Imperial installation nestled among rust-coloured canyons. Reinforced buildings, landing areas and service structures stand against the rock."],
 l04: ["Karthos refugee quarters", "Former depot rooms have been adapted into shared living quarters, with makeshift furniture, supplies and workspaces crowded together."],
 l05: ["Imperial storage vault", "A reinforced warehouse lined with cargo racks, secured containers and heavy industrial doors. Broad aisles allow freight and machinery to be moved."],
 l06: ["Mos Espa marketplace", "A bustling Tatooine market of sun-baked buildings, canvas awnings and crowded stalls trading food, machinery and salvaged goods."],
 l07: ["Swoop garage", "An open-fronted workshop packed with swoop bikes, spare parts and repair benches. Engines and tools fill the shaded bays."],
 l08: ["Meridian auction", "An ornate trading hall with private booths and display platforms. Buyers gather beneath high arches to inspect goods and negotiate purchases."],
 l09: ["Niima Outpost", "A dusty Jakku trading settlement assembled from salvaged structures. Shaded stalls and improvised workshops serve travellers and scavengers."],
 l10: ["Jakku wreck field", "Vast wrecked hulls lie scattered across a sandy expanse, their fractured decks and exposed machinery rising above the dunes."],
 l11: ["Salvage workshop", "A compact workshop filled with reclaimed components, diagnostic screens and a well-used workbench under a patched metal roof."],
 l12: ["Kestrel's Rest", "A green settlement beside waterways and cultivated fields. Low buildings and paths occupy a sheltered valley framed by distant hills."],
 l13: ["Governor's office", "A restrained administrative office with a broad desk, meeting chairs and windows overlooking the surrounding settlement and countryside."],
 l14: ["Coronet City", "A sprawling Corellian port city where towers, industrial docks and transport infrastructure crowd the waterfront."],
 l15: ["Shipbreaking combine", "An enormous industrial yard of cranes, gantries and partially dismantled starships. Workers move between stacked components and repair platforms."],
 l16: ["Aurek-19 exterior", "A stark industrial complex set against rugged mountains and broken terrain. Landing areas and reinforced buildings are connected by service routes."],
 l17: ["Habitation clinic", "A functional medical and residential corridor with treatment spaces, storage cupboards and equipment arranged around communal passageways."],
 l18: ["Lunar observatory", "A monumental observatory on a barren rocky moon. Towering arches and circular structures rise beneath an open sky dominated by a distant planet."],
 l19: ["Relay Bastion", "A large orbital installation of interconnected platforms, docking arms and communications structures, surrounded by the darkness of space."],
 l20: ["Sion Anchorage", "A sprawling spaceborne anchorage with gantries, docking berths and heavy machinery clustered around a vast circular structure."],
 in01: ["Bridge", "The Wayward Hound's compact command deck, with pilot stations, navigation consoles and a shared planning table overlooking the forward viewports."],
 in02: ["Common room", "The Wayward Hound's shared living space, furnished with seating, a dining table, lockers and the everyday equipment of a working crew."],
 in03: ["Engineering", "The Wayward Hound's machinery compartment, where conduits, maintenance benches and ship systems are arranged for inspection and repair."],
 h01: ["Nar Shaddaa", "A dense urban moon of neon-lit thoroughfares, towering buildings and crowded entertainment districts. Commercial activity continues around the clock."],
 h02: ["Coruscant", "A planet-spanning metropolis of soaring towers, layered avenues and busy air traffic. Its monumental civic buildings dominate the skyline."],
 sh01: ["Wayward Hound", "A rugged working starship with a weathered hull, cargo capacity and compact crew accommodations."],
 sh02: ["Eye of Sion", "An immense ring-shaped spacegoing construct with structural supports and engine assemblies arranged around its circumference."],
 sh03: ["Chimaera", "A broad wedge-shaped capital ship with a raised command superstructure and a heavily armoured hull."],
 sh04: ["Republic patrol fighter", "A compact single-seat patrol craft with four wing-mounted engines and a cockpit set into a narrow fuselage."],
 sh05: ["Imperial fighter", "A small military starfighter with a spherical cockpit suspended between tall angular solar-panel wings."],
 sh06: ["Cargo freighter", "A utilitarian medium transport built around a modular cargo hull and heavy propulsion assemblies."],
 sh07: ["Recovery transport", "A sturdy transport with a broad enclosed hull and forward cockpit, designed for hauling personnel and equipment."],
 sh08: ["Salvage shuttle", "A compact industrial shuttle with a glazed cockpit, external machinery and fittings for close-range recovery work."]
});

export const illustrationNames = Object.freeze(Object.fromEntries(Object.entries(illustrations).map(([id,[name]])=>[id,name])));
export const illustrationIds = new Set(Object.keys(illustrations));
export const equipmentIds = new Set(Object.keys(illustrations).filter(id=>id.startsWith('sh')));
export const locationIds = new Set(Object.keys(illustrations).filter(id=>!equipmentIds.has(id)));
export const illustrationCategory = id => equipmentIds.has(id) ? 'Equipment' : 'Locations';

// Carry forward the established scene artwork assignments, allowing multiple
// locations within a scene. A private pack may explicitly override the list.
const sceneLocations = {
 E01:[['l01','l02'],['l03'],['l03'],['l03'],['l04'],['l05'],[]],
 E02:[[],['l06','l07'],['l08'],['l08'],[],[]],
 E03:[[],['l09'],['l10'],['l11'],['l10'],['l10'],[]],
 E04:[[],['l12'],['l13'],[],['l13'],['l12'],[]],
 E05:[['l14'],[],['l15'],['l15'],['l15'],['l15'],[]],
 E06:[[],['l16'],['l17'],['l17'],['l16'],['l17'],[]],
 E08:[[],['l18'],['l18'],['l18'],[],['l18'],[]],
 E09:[[],['l19'],['l19'],['l19'],['l19'],['l19'],[]],
 E10:[[],['l20'],[],[],[],['in02'],[]]
};
export function sceneLocationIds(scene) {
 if(!scene)return [];
 const match=/^(E\d+)-S(\d+)$/.exec(scene.id||'');
 const defaults=match?sceneLocations[match[1]]?.[Number(match[2])-1]||[]:[];
 const explicit=Array.isArray(scene.locationIllustrationIds)?scene.locationIllustrationIds:defaults;
 return [...new Set(explicit.filter(id=>locationIds.has(id)))];
}
// Accept legacy artwork assignments as well as an explicit equipment list.
// Mentioned craft with a known name can also be featured in the read-aloud.
export function sceneEquipmentIds(scene) {
 if(!scene)return [];
 const explicit=Array.isArray(scene.equipmentIllustrationIds)?scene.equipmentIllustrationIds:null;
 const legacy=Array.isArray(scene.locationIllustrationIds)?scene.locationIllustrationIds:[];
 const names=String(scene.player||'').toLowerCase();
 const mentioned=[...equipmentIds].filter(id=>names.includes(illustrationNames[id].toLowerCase())||(id==='sh05'&&/\btie[ -]fighter\b/i.test(names)));
 return [...new Set([...legacy,...(explicit??mentioned)].filter(id=>equipmentIds.has(id)))];
}
const legacyOverview={E01:'l01',E02:'l06',E03:'l09',E04:'l12',E05:'l14',E06:'l16',E08:'l18',E09:'l19',E10:'l20'};
export function locationRevealKeys(ep,scene,id) {
 const primary='art:'+scene.id+':'+id;
 const keys=[primary,'art:'+scene.id];
 // A previously released overview image remains published, and can be managed
 // from the first scene in which that same location is actually available.
 if(legacyOverview[ep.id]===id&&ep.scenes.find(s=>sceneLocationIds(s).includes(id))?.id===scene.id)keys.push('art:episode:'+ep.id);
 return keys;
}
export function illustrationDetails(id) {
 const [title,text]=illustrations[id]||[];
 return title?{title,text,illustrationId:id}:null;
}
export function withIllustrationDetails(body) {
 const details=illustrationDetails(body.illustrationId);
 if(!details)return body;
 // Supply missing legacy descriptions; do not discard existing custom copy.
 return {...body,title:body.locationProfile&&body.title?body.title:details.title,text:body.text||details.text};
}

// Preserve the original starfield illustrations, but use isolated artwork in the app.
export const illustrationAsset = id => 'assets/illustrations/'+(['sh02','sh03'].includes(id)?id+'-cutout':id)+'.webp';
