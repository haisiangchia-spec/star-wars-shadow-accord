// Recommended session-zero builds; no campaign spoilers. Official playbooks: https://evilhat.com/wp-content/uploads/2022/04/SaV-Release-Sheets.pdf
export const concepts=[
  {
    "template": "PC01",
    "id": "calder",
    "name": "Ryn Calder",
    "species": "Human",
    "archetype": "Battlefield Protector",
    "playbook": "Muscle",
    "starting": "Unstoppable",
    "ability": "Bodyguard",
    "actions": {
      "Scrap": 2,
      "Command": 1,
      "Doctor": 1,
      "Study": 1,
      "Scramble": 1,
      "Skulk": 1
    },
    "heritage": "Colonist",
    "background": "Military",
    "alias": "Ash",
    "vice": "Obligation",
    "gender": "male"
  },
  {
    "template": "PC01",
    "id": "venn",
    "name": "Korr Venn",
    "species": "Zabrak",
    "archetype": "Assault Veteran",
    "playbook": "Muscle",
    "starting": "Unstoppable",
    "ability": "Wrecking Crew",
    "actions": {
      "Scrap": 2,
      "Command": 1,
      "Scramble": 2,
      "Skulk": 1,
      "Study": 1
    },
    "heritage": "Xeno",
    "background": "Military",
    "alias": "Bastion",
    "vice": "Obligation",
    "gender": "male"
  },
  {
    "template": "PC01",
    "id": "ralbek",
    "name": "Tav Ral'bek",
    "species": "Bothan",
    "archetype": "Rebel Commander",
    "playbook": "Muscle",
    "starting": "Unstoppable",
    "ability": "Backup",
    "actions": {
      "Scrap": 2,
      "Command": 2,
      "Consort": 1,
      "Study": 1,
      "Scramble": 1
    },
    "heritage": "Xeno",
    "background": "Military",
    "alias": "Banner",
    "vice": "Obligation",
    "gender": "male"
  },
  {
    "template": "PC02",
    "id": "vey",
    "name": "Cassian Vey",
    "species": "Human",
    "archetype": "Imperial Diplomat",
    "playbook": "Speaker",
    "starting": "Air of Respectability",
    "ability": "Subterfuge",
    "actions": {
      "Consort": 2,
      "Command": 2,
      "Study": 1,
      "Sway": 2
    },
    "heritage": "Imperial",
    "background": "Military",
    "alias": "Cipher",
    "vice": "Luxury",
    "gender": "male"
  },
  {
    "template": "PC02",
    "id": "niro",
    "name": "Vares Niro",
    "species": "Chiss",
    "archetype": "Intelligence Operative",
    "playbook": "Speaker",
    "starting": "Air of Respectability",
    "ability": "Infiltrator",
    "actions": {
      "Consort": 2,
      "Command": 1,
      "Hack": 1,
      "Skulk": 2,
      "Sway": 1
    },
    "heritage": "Xeno",
    "background": "Military",
    "alias": "Cipher",
    "vice": "Luxury",
    "gender": "male"
  },
  {
    "template": "PC02",
    "id": "nareen",
    "name": "Tal Nareen",
    "species": "Twi'lek",
    "archetype": "Undercover Fixer",
    "playbook": "Speaker",
    "starting": "Air of Respectability",
    "ability": "Favors Owed",
    "actions": {
      "Consort": 2,
      "Command": 1,
      "Hack": 1,
      "Study": 1,
      "Skulk": 1,
      "Sway": 1
    },
    "heritage": "Xeno",
    "background": "Military",
    "alias": "Cipher",
    "vice": "Luxury",
    "gender": "male"
  },
  {
    "template": "PC03",
    "id": "tal",
    "name": "Kiran Tal",
    "species": "Human",
    "archetype": "Hotshot Pilot",
    "playbook": "Pilot",
    "starting": "Ace Pilot",
    "ability": "Punch It!",
    "actions": {
      "Helm": 2,
      "Rig": 1,
      "Scramble": 2,
      "Scrap": 1,
      "Sway": 1
    },
    "heritage": "Spacer",
    "background": "Labor",
    "alias": "Drift",
    "vice": "Pleasure",
    "gender": "male"
  },
  {
    "template": "PC03",
    "id": "voss",
    "name": "Saren Voss",
    "species": "Mirialan",
    "archetype": "Salvage Engineer",
    "playbook": "Pilot",
    "starting": "Ace Pilot",
    "ability": "Side Job",
    "actions": {
      "Helm": 2,
      "Rig": 2,
      "Study": 1,
      "Scramble": 1,
      "Consort": 1
    },
    "heritage": "Xeno",
    "background": "Labor",
    "alias": "Drift",
    "vice": "Pleasure",
    "gender": "male"
  },
  {
    "template": "PC03",
    "id": "taan",
    "name": "Ashar Taan",
    "species": "Togruta",
    "archetype": "Frontier Smuggler",
    "playbook": "Pilot",
    "starting": "Ace Pilot",
    "ability": "Traveler",
    "actions": {
      "Helm": 2,
      "Rig": 1,
      "Skulk": 1,
      "Consort": 2,
      "Sway": 1
    },
    "heritage": "Xeno",
    "background": "Labor",
    "alias": "Drift",
    "vice": "Pleasure",
    "gender": "male"
  }
];
export const actionNames=['Doctor','Hack','Rig','Study','Helm','Scramble','Scrap','Skulk','Attune','Command','Consort','Sway'];
export const fixed={Muscle:{Scrap:2,Command:1},Speaker:{Consort:2,Command:1},Pilot:{Helm:2,Rig:1}};
export function validateConcept(c,actions=c.actions){if(!fixed[c.playbook]||Object.keys(actions).some(a=>!actionNames.includes(a)))throw Error('Invalid playbook or action');let sum=0;for(const a of actionNames){const n=actions[a]??0;if(!Number.isInteger(n)||n<0||n>2||n<(fixed[c.playbook][a]||0))throw Error('Invalid starting rating: '+a);sum+=n}if(sum!==7)throw Error('Starting actions must total seven dots');return true}
export function buildConcept(c,changes={}){const a=changes.actions||c.actions;validateConcept(c,a);const name=String(changes.name??c.name).trim();if(!name)throw Error('Name required');return {name,alias:String(changes.alias??c.alias).trim(),species:c.species,gender:'male',archetype:c.archetype,concept_id:c.id,playbook:c.playbook,heritage:c.heritage,background:c.background,vice:c.vice,actions:{...a},abilities:[c.starting,c.ability]}}
