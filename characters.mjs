// Player-safe starting descriptions for the prepared Shadow Accord roster.
// Only public-facing roles, appearance or manner are included. Never use the GM
// registry's role, secrets, motives, connections or unrevealed outcomes here.
const descriptions = Object.freeze({
 N01:"A composed New Republic mission contact who briefs crews and coordinates independent field assignments. Her manner is professional and direct.",
 N02:"A disciplined military officer with a measured, commanding presence. He speaks with the precision of someone accustomed to command.",
 N03:"A veteran accustomed to the practical realities of frontier life, with the bearing of someone who has spent years around military crews.",
 N04:"A reserved, purposeful figure with a disciplined bearing. Their conversation is careful and their movements deliberate.",
 N05:"A thoughtful, technically minded individual who pays close attention to practical details and chooses their words carefully.",
 N06:"An accomplished pilot whose confidence and competitive spirit are readily apparent. She knows her way around the frontier's flight circuits.",
 N07:"A capable engineer familiar with machinery, ship systems and the practical demands of keeping equipment running.",
 N08:"A seasoned intermediary comfortable arranging introductions, negotiating terms and navigating the frontier's networks of acquaintances.",
 N09:"A settlement governor responsible for local administration and the needs of the community. He carries himself with quiet authority.",
 N10:"A polished senator, accustomed to public discussion, formal meetings and the careful language of political negotiation.",
 N11:"A senior military figure with a formal air, used to giving orders and dealing with officers, officials and delegations.",
 N12:"A practiced broker who approaches negotiations with an eye for value, discretion and the opportunities a transaction might present.",
 N13:"A professional buyer representing commercial interests, accustomed to assessing offers and negotiating the conditions of a purchase.",
 N14:"A reserved individual who listens closely and takes time to assess unfamiliar people and surroundings before speaking.",
 N15:"A compact astromech droid equipped for navigation, diagnostics and routine mechanical assistance, communicating in characteristic beeps.",
 N16:"A depot commander charged with overseeing the facility and coordinating the personnel assigned to it.",
 N17:"A sergeant with a soldier's practical manner, responsible for carrying out instructions and keeping personnel organized.",
 N18:"A civilian representative who speaks on behalf of local residents and raises their everyday concerns in discussions with outsiders.",
 N19:"An intelligence professional accustomed to evaluating information, questioning accounts and operating in demanding circumstances.",
 SN01:"A competitive racer with an outgoing, confident manner, at home around fast vehicles and the crowds that gather to watch them.",
 SN02:"An energetic event promoter who knows how to draw a crowd, arrange competitions and turn a spectacle into business.",
 SN03:"A meticulous mechanic with a methodical approach to repairs, diagnostics and the maintenance of temperamental machinery.",
 SN04:"A collector with a dramatic flair and an appreciation for distinctive objects, spirited bargaining and a well-played wager.",
 SN05:"An independent salvager familiar with wreck sites, recovery equipment and the hard bargaining of the salvage trade.",
 SN06:"An inventive engineer who enjoys solving technical problems but insists on practical precautions around unfamiliar machinery.",
 SN07:"A discreet broker accustomed to connecting people and trading information through the frontier's informal commercial networks.",
 SN08:"A compassionate frontier physician experienced in treating patients with limited facilities and supplies.",
 SN09:"A quiet, self-contained figure whose formal bearing suggests long experience in disciplined surroundings.",
 SN10:"A droid with a purposeful manner who takes an active interest in the concerns and welfare of other droids.",
 SN11:"An enthusiastic naturalist familiar with wildlife, tracks and the landscapes found beyond settled areas.",
 SN12:"A thoughtful dejarik player with a patient, analytical approach to contests of strategy and the choices they present.",
 SN13:"An independent individual with a practical manner, accustomed to making their own way and handling unfamiliar travelers.",
 SN14:"A courier remembered for traveling between settlements and performing the ordinary work of delivering people, goods or messages.",
 CAN01:"A New Republic patrol pilot with a steady, practical manner and experience flying along the frontier.",
 CAN02:"A tall Lasat veteran and experienced pilot with a direct manner and a distinctive, imposing presence.",
 CAN03:"An imposing armored figure and local daimyo, recognized by his distinctive Mandalorian armor and measured authority.",
 CAN04:"A highly capable operative with a composed, observant manner and distinctive dark field attire.",
 CAN05:"A poised figure in elaborate clothing with an authoritative manner, accustomed to leading expeditions and directing personnel.",
 CAN06:"A senior Imperial officer with a formal, disciplined demeanor and long experience of military command.",
 CAN07:"A tall, imposing figure with a controlled bearing, traveling in practical robes and carrying himself with quiet confidence.",
 CAN08:"A young, alert operative whose focused manner and purposeful movements suggest considerable discipline.",
 CAN09:"A blue-skinned Chiss officer with red eyes, a composed manner and a strikingly analytical approach to conversation.",
 CAN10:"An outspoken mechanic in Mos Eisley, experienced in starship repairs and accustomed to working with an assortment of droids."
});
const clean=value=>typeof value==='string'?value.trim():'';
export const undisclosedCharacterDescription="A character whose name or likeness has been introduced; further details have not yet been shared.";
export function preparedCharacterDescription(n,episodes=[]){
 // An actual prepared player introduction takes precedence over all defaults.
 for(const ep of episodes||[])for(const sc of ep.scenes||[]){
  const intro=clean(sc.characterIntroductions?.[n.id]);if(intro)return intro;
 }
 return clean(n.playerDescription)||clean(n.publicDescription)||descriptions[String(n.id||'').toUpperCase()]||"A figure in the campaign whose background and role can be revealed as the crew gets to know them.";
}
export function visibleCharacterDescription(body){
 // Don't release new narrative based on a name/portrait-only legacy reveal.
 return clean(body?.text)||clean(body?.summary)||undisclosedCharacterDescription;
}
