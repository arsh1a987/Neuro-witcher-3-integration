// =============================================================================
// Neuro Probe - Gwent: rules primer, deck readouts and deck building, and live matches.
// In a match Neuro reads the board (neuro_gwent_board) and plays her own cards through the
// Flash board's public API; turn/round sounds from Flash trigger her nudges.
// Script can only reach PUBLIC Flash members, so a few things still need key presses from
// outside the game: confirming a leader ability or a Scorch card, picking cards in choice
// dialogs (which cards to redraw, which card a medic brings back).
// A move lands one Flash frame after it starts, and the game's own tick stops while a menu
// is open: the bridge must call neuro_menu_tick() a few times a second during matches.
// =============================================================================

function NPGwent() : CR4GwintManager
{
	return theGame.GetGwintManager();
}

function NPGwentFactionName( f : eGwintFaction ) : string
{
	switch( f )
	{
		case GwintFaction_NothernKingdom:	return "Northern Realms";
		case GwintFaction_Nilfgaard:		return "Nilfgaard";
		case GwintFaction_Scoiatael:		return "Scoia'tael";
		case GwintFaction_NoMansLand:		return "Monsters";
		case GwintFaction_Skellige:			return "Skellige";
	}
	return "Neutral";
}

function NPGwentFactionPerk( f : eGwintFaction ) : string
{
	switch( f )
	{
		case GwintFaction_NothernKingdom:	return "draws a card every time it wins a round";
		case GwintFaction_Nilfgaard:		return "wins any round that ends in a tie";
		case GwintFaction_Scoiatael:		return "decides who goes first";
		case GwintFaction_NoMansLand:		return "keeps one random unit on the board after each round";
		case GwintFaction_Skellige:			return "two random units come back from the discard pile at the start of round 3";
	}
	return "";
}

function NPGwentFactionOf( n : name, out f : eGwintFaction ) : bool
{
	switch( n )
	{
		case 'north':
		case 'northern':
		case 'realms':		f = GwintFaction_NothernKingdom;	return true;
		case 'nilfgaard':	f = GwintFaction_Nilfgaard;			return true;
		case 'scoiatael':
		case 'scoia':
		case 'elves':		f = GwintFaction_Scoiatael;			return true;
		case 'monsters':	f = GwintFaction_NoMansLand;		return true;
		case 'skellige':	f = GwintFaction_Skellige;			return true;
	}
	return false;
}

function NPGwentIsUnit( card : SCardDefinition ) : bool
{
	return ( card.typeFlags & GwintType_Creature ) == GwintType_Creature;
}

function NPGwentRow( card : SCardDefinition ) : string
{
	var melee, ranged, siege : bool;

	if( !NPGwentIsUnit( card ) )
	{
		if( ( card.typeFlags & GwintType_Weather ) == GwintType_Weather )
			return "weather";
		return "special";
	}
	melee = ( card.typeFlags & GwintType_Melee ) == GwintType_Melee;
	ranged = ( card.typeFlags & GwintType_Ranged ) == GwintType_Ranged;
	siege = ( card.typeFlags & GwintType_Siege ) == GwintType_Siege;
	if( melee && ranged )	return "agile: close or ranged";
	if( melee )				return "close";
	if( ranged )			return "ranged";
	if( siege )				return "siege";
	return "unit";
}

function NPGwentAbility( e : eGwintEffect ) : string
{
	switch( e )
	{
		case GwintEffect_Draw2:					return "spy";
		case GwintEffect_Nurse:					return "medic";
		case GwintEffect_SummonClones:			return "muster";
		case GwintEffect_SameTypeMorale:		return "tight bond";
		case GwintEffect_ImproveNeightbours:	return "morale boost";
		case GwintEffect_Horn:					return "commander's horn";
		case GwintEffect_MeleeHorn:				return "horn on close row";
		case GwintEffect_RangedHorn:			return "horn on ranged row";
		case GwintEffect_SiegeHorn:				return "horn on siege row";
		case GwintEffect_Scorch:				return "scorch";
		case GwintEffect_MeleeScorch:			return "scorch close row";
		case GwintEffect_SiegeScorch:			return "scorch siege row";
		case GwintEffect_UnsummonDummy:			return "decoy";
		case GwintEffect_ClearSky:				return "clear weather";
		case GwintEffect_ClearWeather:			return "clear weather";
		case GwintEffect_Melee:					return "frost";
		case GwintEffect_Ranged:				return "fog";
		case GwintEffect_Siege:					return "rain";
	}
	return "";
}

// "Foltest - King of Temeria: Pick an Impenetrable Fog card..." (the card's description is only a quote).
function NPGwentLeaderText( p : CNeuroProbe, card : SCardDefinition ) : string
{
	var key, text : string;

	if( card.effectFlags.Size() > 0 )
	{
		switch( card.effectFlags[0] )
		{
			case GwintEffect_MeleeScorch:		key = "gwint_card_tooltip_ldr_melee_scorch";	break;
			case GwintEffect_11thCard:			key = "gwint_card_tooltip_ldr_eleventh_card";	break;
			case GwintEffect_ClearWeather:		key = "gwint_card_tooltip_ldr_clear_weather";	break;
			case GwintEffect_PickWeatherCard:	key = "gwint_card_tooltip_ldr_pick_weather";	break;
			case GwintEffect_PickRainCard:		key = "gwint_card_tooltip_ldr_pick_rain";		break;
			case GwintEffect_PickFogCard:		key = "gwint_card_tooltip_ldr_pick_fog";		break;
			case GwintEffect_PickFrostCard:		key = "gwint_card_tooltip_ldr_pick_frost";		break;
			case GwintEffect_View3EnemyCard:	key = "gwint_card_tooltip_ldr_view_enemy";		break;
			case GwintEffect_ResurectCard:		key = "gwint_card_tooltip_ldr_resurect";		break;
			case GwintEffect_ResurectFromEnemy:	key = "gwint_card_tooltip_ldr_resurect_enemy";	break;
			case GwintEffect_Bin2Pick1:			key = "gwint_card_tooltip_ldr_bin_pick";		break;
			case GwintEffect_MeleeHorn:			key = "gwint_card_tooltip_ldr_melee_horn";		break;
			case GwintEffect_RangedHorn:		key = "gwint_card_tooltip_ldr_range_horn";		break;
			case GwintEffect_SiegeHorn:			key = "gwint_card_tooltip_ldr_siege_horn";		break;
			case GwintEffect_SiegeScorch:		key = "gwint_card_tooltip_ldr_siege_scorch";	break;
			case GwintEffect_CounterKingAbility:	key = "gwint_card_tooltip_ldr_counter_king";	break;
		}
	}
	if( key != "" )
		text = p.StripTags( GetLocStringByKeyExt( key ) );
	if( text == "" )
		text = p.StripTags( GetLocStringByKeyExt( card.description ) );
	return NPClean( GetLocStringByKeyExt( card.title ) ) + " - ability (once per match): " + NPClean( text );
}

// "Blue Stripes Commando (4, close, tight bond)"; heroes marked, specials by their effect.
function NPGwentCardText( card : SCardDefinition ) : string
{
	var i : int;
	var text, ab, abilities : string;

	text = NPClean( GetLocStringByKeyExt( card.title ) );
	if( text == "" )
		text = NameToString( card.cardName );
	for( i = 0; i < card.effectFlags.Size(); i += 1 )
	{
		ab = NPGwentAbility( card.effectFlags[i] );
		if( ab != "" && StrFindFirst( abilities, ab ) < 0 )
		{
			if( abilities != "" )
				abilities += ", ";
			abilities += ab;
		}
	}
	if( NPGwentIsUnit( card ) )
	{
		text += " (" + IntToString( card.power ) + ", " + NPGwentRow( card );
		if( ( card.typeFlags & GwintType_Hero ) == GwintType_Hero )
			text += ", HERO";
		if( abilities != "" )
			text += ", " + abilities;
		text += ")";
	}
	else
	{
		if( abilities == "" )
			abilities = NPGwentRow( card );
		text += " (" + abilities + ")";
	}
	return text;
}

// The deck rules: 22+ units, at most 10 specials (plus heroes and unit strength for the readout).
function NPGwentCount( deck : SDeckDefinition, out units : int, out specials : int, out heroes : int, out strength : int )
{
	var card : SCardDefinition;
	var i : int;
	var found : bool;

	units = 0;
	specials = 0;
	heroes = 0;
	strength = 0;
	for( i = 0; i < deck.cards.Size(); i += 1 )
	{
		found = NPGwent().GetGwentCard( deck.cards[i], card );
		if( !found )
			continue;
		if( NPGwentIsUnit( card ) )
		{
			units += 1;
			strength += card.power;
			if( ( card.typeFlags & GwintType_Hero ) == GwintType_Hero )
				heroes += 1;
		}
		else
			specials += 1;
	}
}

function NPGwentCountIn( cards : array< name >, n : name ) : int
{
	var i, c : int;

	for( i = 0; i < cards.Size(); i += 1 )
		if( cards[i] == n )
			c += 1;
	return c;
}

function NPGwentId( p : CNeuroProbe, n : name ) : int
{
	var i : int;

	i = p.gwentCards.FindFirst( n );
	if( i < 0 )
	{
		p.gwentCards.PushBack( n );
		i = p.gwentCards.Size() - 1;
	}
	return i;
}

// Some quest matches force a faction; that deck is the one that plays.
function NPGwentSelected() : eGwintFaction
{
	var f : eGwintFaction;

	f = NPGwent().GetForcedFaction();
	if( f == GwintFaction_Neutral )
		f = NPGwent().GetSelectedPlayerDeck();
	return f;
}

// The deck screen: its own menu before a match, or a page inside the game menu.
function NPGwentDeckMenu() : CR4DeckBuilderMenu
{
	var root : CR4MenuBase;
	var builder : CR4DeckBuilderMenu;

	root = (CR4MenuBase)theGame.GetGuiManager().GetRootMenu();
	if( !root )
		return NULL;
	builder = (CR4DeckBuilderMenu)root;
	if( !builder )
		builder = (CR4DeckBuilderMenu)root.GetLastChild();
	return builder;
}

function NPGwentGameMenu() : CR4GwintGameMenu
{
	return (CR4GwintGameMenu)theGame.GetGuiManager().GetRootMenu();
}

// Leader, counts, strength, every card (grouped), what the collection could add, leaders owned.
function NPGwentDeckText( p : CNeuroProbe, f : eGwintFaction ) : string
{
	var gm : CR4GwintManager;
	var deck : SDeckDefinition;
	var card : SCardDefinition;
	var seen, owned, leaders : array< name >;
	var lines, extra : array< string >;
	var scores, extraScores : array< float >;
	var i, units, specials, heroes, strength, inDeck, have, n : int;
	var text, list, adds : string;
	var found : bool;

	gm = NPGwent();
	found = gm.GetFactionDeck( f, deck );
	if( !found || !deck.unlocked )
		return NPGwentFactionName( f ) + " deck isn't unlocked yet (win or buy its cards first)";

	NPGwentCount( deck, units, specials, heroes, strength );
	for( i = 0; i < deck.cards.Size(); i += 1 )
	{
		found = gm.GetGwentCard( deck.cards[i], card );
		if( !found || seen.Contains( deck.cards[i] ) )
			continue;
		seen.PushBack( deck.cards[i] );
		n = NPGwentCountIn( deck.cards, deck.cards[i] );
		list = "[g" + IntToString( NPGwentId( p, deck.cards[i] ) ) + "] " + NPGwentCardText( card );
		if( n > 1 )
			list += " x" + IntToString( n );
		lines.PushBack( list );
		scores.PushBack( (float)card.power );
	}

	text = NPGwentFactionName( f ) + " deck";
	if( f == NPGwentSelected() )
		text += " (selected)";
	text += ". Perk: " + NPGwentFactionPerk( f ) + ".";
	found = gm.GetGwentCard( deck.leaderCard, card );
	if( found )
		text += "<br>Leader: [g" + IntToString( NPGwentId( p, deck.leaderCard ) ) + "] " + NPGwentLeaderText( p, card );
	text += "<br>" + IntToString( units ) + " units (need 22+), " + IntToString( specials ) + " specials (max 10), " + IntToString( heroes ) + " heroes, total strength " + IntToString( strength );
	if( units < 22 )
		text += " - NOT PLAYABLE: add " + IntToString( 22 - units ) + " more units";
	if( specials > 10 )
		text += " - NOT PLAYABLE: remove " + IntToString( specials - 10 ) + " specials";
	text += "<br>Cards (neuro_gwent_remove(g)):<br>" + p.SortedText( lines, scores, "none", "gwent_deck" );

	// owned copies not in this deck, same faction or neutral, strongest first
	owned = gm.GetPlayerCollection();
	seen.Clear();
	for( i = 0; i < owned.Size(); i += 1 )
	{
		if( seen.Contains( owned[i] ) )
			continue;
		seen.PushBack( owned[i] );
		found = gm.GetGwentCard( owned[i], card );
		if( !found || ( card.faction != f && card.faction != GwintFaction_Neutral ) )
			continue;
		have = gm.GetPlayerCardCount( owned[i] );
		inDeck = NPGwentCountIn( deck.cards, owned[i] );
		if( have <= inDeck )
			continue;
		adds = "[g" + IntToString( NPGwentId( p, owned[i] ) ) + "] " + NPGwentCardText( card ) + " " + IntToString( have - inDeck ) + " spare";
		extra.PushBack( adds );
		extraScores.PushBack( (float)card.power );
	}
	if( extra.Size() > 0 )
		text += "<br>Could add (neuro_gwent_add(g)):<br>" + p.SortedText( extra, extraScores, "none", "gwent_spare" );

	leaders = gm.GetPlayerLeaderCollection();
	adds = "";
	for( i = 0; i < leaders.Size(); i += 1 )
	{
		found = gm.GetGwentCard( leaders[i], card );
		if( found && card.faction == f && leaders[i] != deck.leaderCard )
			adds += "<br>[g" + IntToString( NPGwentId( p, leaders[i] ) ) + "] " + NPGwentLeaderText( p, card );
	}
	if( adds != "" )
		text += "<br>Other leaders (neuro_gwent_leader(g)):" + adds;
	return text;
}

function NPGwentRefreshBuilder()
{
	var builder : CR4DeckBuilderMenu;

	builder = NPGwentDeckMenu();
	if( builder )
		builder.NeuroRefresh();
}

@addMethod(CR4DeckBuilderMenu)
public function NeuroRefresh()
{
	SendDeckInformation();
	SendCollectionInformation();
	SendLeaderCollectionInformation();
}

// The deck screen opens before every match: tell Neuro what she can do there.
@wrapMethod(CR4DeckBuilderMenu)
function OnConfigUI()
{
	wrappedMethod();
	NeuroProbe().Notify( "Gwent deck screen: " + NPGwentFactionName( NPGwentSelected() ) + " selected. neuro_gwent_deck() to review, neuro_gwent_add/remove(g) to edit, neuro_gwent_start() to begin the match" );
}

// Scoia'tael perk: the game asks who goes first.
@wrapMethod(CR4GwintGameMenu)
function OnChooseCoinFlip()
{
	wrappedMethod();
	NeuroProbe().Notify( "Gwent: Scoia'tael perk - choose who goes first: neuro_gwent_first(true) to go first, neuro_gwent_first(false) to let the opponent start" );
}

@addMethod(CR4GwintGameMenu)
public function NeuroChooseFirst( first : bool ) : bool
{
	if( !chooseTurnPopup )
		return false;
	if( first )
		chooseTurnPopup.OnUserFeedback( "enter-gamepad_A" );
	else
		chooseTurnPopup.OnUserFeedback( "escape-gamepad_B" );
	return true;
}

@wrapMethod(CR4GwintGameMenu)
function OnMatchResult( pWon : bool )
{
	wrappedMethod( pWon );
	if( pWon )
		NeuroProbe().Notify( "Gwent: Geralt WON the match" );
	else
		NeuroProbe().Notify( "Gwent: Geralt lost the match" );
}

// ------------------------------------------------------------------ commands

// neuro_gwent_rules / neuro_gwent_rules(abilities | factions | decks)
exec function neuro_gwent_rules( optional topic : name )
{
	var t : string;

	if( topic == 'abilities' )
		t = "Gwent abilities: SPY plays on the opponent's side (adds to their score) and you draw 2 cards. MEDIC brings back a unit from your discard pile. MUSTER plays every copy of that card from your deck at once. TIGHT BOND: copies next to each other double each other. MORALE BOOST gives +1 to every other unit in its row. AGILE units go in close or ranged. HERO cards ignore weather and special effects. COMMANDER'S HORN doubles a row. SCORCH destroys the strongest card(s) on the board (row scorch: the strongest in the enemy row if that row totals 10+). DECOY takes a card back to your hand (great for re-using spies and medics). WEATHER: frost (close), fog (ranged), rain (siege) cut every non-hero unit in that row to 1 on both sides; CLEAR WEATHER removes it.";
	else if( topic == 'factions' )
		t = "Gwent factions: Northern Realms " + NPGwentFactionPerk( GwintFaction_NothernKingdom ) + ". Nilfgaard " + NPGwentFactionPerk( GwintFaction_Nilfgaard ) + ". Scoia'tael " + NPGwentFactionPerk( GwintFaction_Scoiatael ) + ". Monsters: " + NPGwentFactionPerk( GwintFaction_NoMansLand ) + ". Skellige: " + NPGwentFactionPerk( GwintFaction_Skellige ) + ". Neutral cards fit any deck. The leader card gives one special ability per match.";
	else if( topic == 'decks' )
		t = "Gwent deck building: at least 22 unit cards, at most 10 special cards. Keep it lean: every card you add makes your best cards rarer to draw. Spies and medics win the card race, muster and tight bond give big rows, heroes are safe from weather and scorch. Carry a Clear Weather if you play weather-weak rows, a Decoy to re-use spies, and a Horn for your strongest row. Win more cards from innkeepers and merchants, and by beating players.";
	else
		t = "Gwent basics: a match is best of 3 rounds. You start with 10 cards (and may redraw 2); there is no drawing between rounds except abilities, so cards are your real resource. Each turn you play one card onto your close, ranged or siege row; the round ends when both players pass and the higher total strength wins it. Lose 2 rounds and you lose the match. The classic plan: win a round while spending fewer cards, or pass early to save cards when behind. More: neuro_gwent_rules(abilities | factions | decks).";
	NeuroProbe().Notify( t );
}

// All decks at a glance, or one in detail: neuro_gwent_deck(skellige)
exec function neuro_gwent_deck( optional faction : name )
{
	var f : eGwintFaction;
	var known : bool;

	known = NPGwentFactionOf( faction, f );
	if( !known )
		f = NPGwentSelected();
	NeuroProbe().Notify( NPGwentDeckText( NeuroProbe(), f ) );
}

exec function neuro_gwent_decks()
{
	var gm : CR4GwintManager;
	var deck : SDeckDefinition;
	var f : eGwintFaction;
	var i : int;
	var text : string;
	var found : bool;

	gm = NPGwent();
	text = "Gwent decks (neuro_gwent_select(faction), neuro_gwent_deck(faction)):";
	for( i = 1; i <= 5; i += 1 )
	{
		f = (eGwintFaction)i;
		found = gm.GetFactionDeck( f, deck );
		if( !found || !deck.unlocked )
			continue;
		if( deck.cards.Size() == 0 )
			continue;		// nothing to play or build there yet
		text += "<br>" + NPGwentFactionName( f ) + ": " + IntToString( deck.cards.Size() ) + " cards";
		if( f == NPGwentSelected() )
			text += " (selected)";
	}
	NeuroProbe().Notify( text );
}

exec function neuro_gwent_select( faction : name )
{
	var f : eGwintFaction;
	var deck : SDeckDefinition;
	var known, found : bool;

	if( NPGwent().GetForcedFaction() != GwintFaction_Neutral )
	{
		NeuroProbe().Notify( "gwent: this match must be played with " + NPGwentFactionName( NPGwent().GetForcedFaction() ) );
		return;
	}
	known = NPGwentFactionOf( faction, f );
	found = NPGwent().GetFactionDeck( f, deck );
	if( !known || !found || !deck.unlocked )
	{
		NeuroProbe().Notify( "gwent: pick an unlocked deck: north, nilfgaard, scoiatael, monsters or skellige" );
		return;
	}
	NPGwent().SetSelectedPlayerDeck( f );
	NPGwentRefreshBuilder();
	NeuroProbe().Notify( "Playing " + NPGwentFactionName( f ) + " (" + NPGwentFactionPerk( f ) + ")" );
}

// Add a card from the collection to the selected deck (its faction or neutral).
exec function neuro_gwent_add( id : int )
{
	var p : CNeuroProbe;
	var gm : CR4GwintManager;
	var card : SCardDefinition;
	var deck : SDeckDefinition;
	var f : eGwintFaction;
	var found : bool;

	p = NeuroProbe();
	gm = NPGwent();
	f = NPGwentSelected();
	if( id < 0 || id >= p.gwentCards.Size() )
	{
		p.Notify( "gwent: no card g" + IntToString( id ) + ", see neuro_gwent_deck()" );
		return;
	}
	found = gm.GetGwentCard( p.gwentCards[id], card );
	gm.GetFactionDeck( f, deck );
	if( !found || ( card.faction != f && card.faction != GwintFaction_Neutral ) )
		p.Notify( "gwent: that card doesn't fit the " + NPGwentFactionName( f ) + " deck" );
	else if( gm.GetPlayerCardCount( p.gwentCards[id] ) <= NPGwentCountIn( deck.cards, p.gwentCards[id] ) )
		p.Notify( "gwent: no spare copy of " + NPGwentCardText( card ) );
	else
	{
		gm.AddCardToDeck( f, gm.GetGwentCardIndex( p.gwentCards[id] ) );
		NPGwentRefreshBuilder();
		p.Notify( "Added " + NPGwentCardText( card ) + " to the " + NPGwentFactionName( f ) + " deck" );
	}
}

exec function neuro_gwent_remove( id : int )
{
	var p : CNeuroProbe;
	var gm : CR4GwintManager;
	var card : SCardDefinition;
	var deck : SDeckDefinition;
	var f : eGwintFaction;

	p = NeuroProbe();
	gm = NPGwent();
	f = NPGwentSelected();
	gm.GetFactionDeck( f, deck );
	if( id < 0 || id >= p.gwentCards.Size() || !deck.cards.Contains( p.gwentCards[id] ) )
	{
		p.Notify( "gwent: card g" + IntToString( id ) + " isn't in the " + NPGwentFactionName( f ) + " deck" );
		return;
	}
	gm.GetGwentCard( p.gwentCards[id], card );
	gm.RemoveCardFromDeck( f, gm.GetGwentCardIndex( p.gwentCards[id] ) );
	NPGwentRefreshBuilder();
	p.Notify( "Removed " + NPGwentCardText( card ) + " from the " + NPGwentFactionName( f ) + " deck" );
}

exec function neuro_gwent_leader( id : int )
{
	var p : CNeuroProbe;
	var gm : CR4GwintManager;
	var card : SCardDefinition;
	var deck : SDeckDefinition;
	var f : eGwintFaction;
	var leaders : array< name >;
	var found : bool;

	p = NeuroProbe();
	gm = NPGwent();
	f = NPGwentSelected();
	leaders = gm.GetPlayerLeaderCollection();
	if( id < 0 || id >= p.gwentCards.Size() || !leaders.Contains( p.gwentCards[id] ) )
	{
		p.Notify( "gwent: g" + IntToString( id ) + " isn't a leader Geralt owns" );
		return;
	}
	found = gm.GetGwentCard( p.gwentCards[id], card );
	gm.GetFactionDeck( f, deck );
	if( !found || card.faction != f )
	{
		p.Notify( "gwent: that leader belongs to another faction" );
		return;
	}
	deck.leaderCard = p.gwentCards[id];
	gm.SetFactionDeck( f, deck );
	NPGwentRefreshBuilder();
	p.Notify( "New leader: " + NPGwentLeaderText( p, card ) );
}

// On the deck screen before a match: check the deck and start.
exec function neuro_gwent_start()
{
	var builder : CR4DeckBuilderMenu;
	var gm : CR4GwintManager;
	var deck : SDeckDefinition;
	var units, specials, heroes, strength : int;

	gm = NPGwent();
	builder = NPGwentDeckMenu();
	if( !builder || !gm.gameRequested )
	{
		NeuroProbe().Notify( "gwent: challenge someone first: talk to a Gwent player and pick the [Gwent] option" );
		return;
	}
	gm.GetFactionDeck( NPGwentSelected(), deck );
	NPGwentCount( deck, units, specials, heroes, strength );
	if( units < 22 || specials > 10 )
	{
		NeuroProbe().Notify( "gwent: the deck isn't playable (" + IntToString( units ) + " units, need 22+; " + IntToString( specials ) + " specials, max 10)" );
		return;
	}
	NeuroProbe().Notify( "Starting the Gwent match with " + NPGwentFactionName( NPGwentSelected() ) );
	builder.CloseMenu();		// closing the deck screen with a game requested starts the match
}

exec function neuro_gwent_first( first : bool )
{
	var menu : CR4GwintGameMenu;
	var ok : bool;

	menu = NPGwentGameMenu();
	if( menu )
		ok = menu.NeuroChooseFirst( first );
	if( !ok )
		NeuroProbe().Notify( "gwent: there's no who-goes-first choice open" );
	else if( first )
		NeuroProbe().Notify( "Geralt goes first" );
	else
		NeuroProbe().Notify( "The opponent goes first" );
}


// ------------------------------------------------------------------ live match (Flash board)
// Values from the board's ActionScript (CardTemplate / CardManager):
//   types: 1 close, 2 ranged, 4 siege, 8 unit, 16 weather, 64 horn, 128 hero, 256 spy,
//          2048 global effect (Scorch), 16384 leader
//   effects: 23 frost, 24 fog, 25 rain, 26 decoy, 30 clear weather, 33 medic

struct NPGwentCard
{
	var id : int;			// Flash instanceId, stable for the match
	var slot : int;			// position in its holder
	var index : int;		// card index in the game's card list
	var power : int;		// strength shown on the card now
	var types : int;
	var effects : array< int >;
	var title : string;
}

struct NPGwentSnap
{
	var ok, myTurn, mePassed, oppPassed, hasLeader, leaderReady : bool;
	var phase : string;		// Flash game-flow state
	var round, myLives, oppLives, myScore, oppScore, oppHand : int;
	var myRow, oppRow, mineRow, oppRowOf : array< int >;	// row scores: close, ranged, siege
	var myHorn, oppHorn : array< bool >;
	var hand, mine, opp, weather, grave : array< NPGwentCard >;
	var leader : NPGwentCard;
}

function NPGwentFlash() : CScriptedFlashSprite
{
	var menu : CR4GwintGameMenu;

	menu = NPGwentGameMenu();
	if( !menu )
		return NULL;
	return menu.GetMenuFlash();
}

function NPGwentFlow() : CScriptedFlashObject
{
	var root : CScriptedFlashSprite;

	root = NPGwentFlash();
	if( !root )
		return NULL;
	return root.GetMemberFlashObject( "gameFlowController" );
}

function NPGwentCM() : CScriptedFlashObject
{
	var root : CScriptedFlashSprite;

	root = NPGwentFlash();
	if( !root )
		return NULL;
	return root.GetMemberFlashObject( "_cardManager" );
}

function NPGwentBoard() : CScriptedFlashObject
{
	var cm : CScriptedFlashObject;

	cm = NPGwentCM();
	if( !cm )
		return NULL;
	return cm.GetMemberFlashObject( "boardRenderer" );
}

// AS3 vectors: elements by index (their .length isn't readable from script)
function NPFlashAt( v : CScriptedFlashObject, i : int ) : CScriptedFlashObject
{
	if( !v )
		return NULL;
	return v.GetMemberFlashObject( IntToString( i ) );
}

function NPFlashText( o : CScriptedFlashObject, a : string, optional b : string ) : string
{
	var c : CScriptedFlashObject;

	if( !o )
		return "";
	c = o.GetMemberFlashObject( a );
	if( c && b != "" )
		c = c.GetMemberFlashObject( b );
	if( !c )
		return "";
	return c.GetMemberFlashString( "text" );
}

function NPGwentCtrl( player : int ) : CScriptedFlashObject
{
	var flow : CScriptedFlashObject;

	flow = NPGwentFlow();
	if( !flow )
		return NULL;
	return NPFlashAt( flow.GetMemberFlashObject( "playerControllers" ), player );
}

function NPGwentState() : string
{
	var flow, sm : CScriptedFlashObject;

	flow = NPGwentFlow();
	if( !flow )
		return "";
	sm = flow.GetMemberFlashObject( "stateMachine" );
	if( !sm )
		return "";
	return sm.GetMemberFlashString( "currentState" );
}

function NPGwentCards( board : CScriptedFlashObject, holderName : string ) : array< NPGwentCard >
{
	var holder, list, slot, inst, tpl : CScriptedFlashObject;
	var res : array< NPGwentCard >;
	var c : NPGwentCard;
	var cdef : SCardDefinition;
	var i, j : int;
	var s : string;
	var found : bool;

	if( !board )
		return res;
	holder = board.GetMemberFlashObject( holderName );
	if( !holder )
		return res;
	list = holder.GetMemberFlashObject( "cardSlotsList" );
	for( i = 0; i < 40; i += 1 )
	{
		slot = NPFlashAt( list, i );
		if( !slot )
			break;
		inst = slot.GetMemberFlashObject( "cardInstance" );
		if( !inst )
			continue;
		tpl = inst.GetMemberFlashObject( "templateRef" );
		c.id = inst.GetMemberFlashInt( "instanceId" );
		c.slot = i;
		c.effects.Clear();
		c.index = -1;
		c.power = 0;
		c.types = 0;
		c.title = "";
		if( tpl )
		{
			c.index = tpl.GetMemberFlashInt( "index" );
			c.power = tpl.GetMemberFlashInt( "power" );
			c.title = tpl.GetMemberFlashString( "title" );
			// types/effects from the game's card list: same bits as Flash's (its uint typeArray reads back as 0)
			found = NPGwent().GetGwentCardByIndex( c.index, cdef );
			if( found )
			{
				c.types = cdef.typeFlags;
				for( j = 0; j < cdef.effectFlags.Size(); j += 1 )
					c.effects.PushBack( (int)cdef.effectFlags[j] );
			}
		}
		s = NPFlashText( slot, "mcPowerIndicator", "txtPower" );
		if( s != "" )
			c.power = StringToInt( s, c.power );
		res.PushBack( c );
	}
	return res;
}

function NPGwentHas( c : NPGwentCard, bit : int ) : bool
{
	return ( c.types & bit ) == bit;
}

function NPGwentHasFx( c : NPGwentCard, fx : int ) : bool
{
	return c.effects.Contains( fx );
}

function NPGwentIsUnitCard( c : NPGwentCard ) : bool
{
	return NPGwentHas( c, 8 ) && !NPGwentHas( c, 256 );
}

function NPGwentRowName( r : int ) : string
{
	if( r == 0 )
		return "close";
	if( r == 1 )
		return "ranged";
	return "siege";
}

function NPGwentRowOf( rs : name ) : int
{
	switch( rs )
	{
		case 'close':
		case 'melee':	return 0;
		case 'ranged':
		case 'range':	return 1;
		case 'siege':	return 2;
	}
	return -1;
}

function NPGwentRowHolder( player : int, r : int, modif : bool ) : string
{
	var s : string;

	s = "mcP" + IntToString( player + 1 );
	if( r == 0 )
		s += "Melee";
	else if( r == 1 )
		s += "Range";
	else
		s += "Siege";
	if( modif )
		s += "Modif";
	return s;
}

function NPGwentRowScore( board : CScriptedFlashObject, player : int, r : int ) : int
{
	var clip : string;

	clip = "rowScoreP" + IntToString( player + 1 );
	if( r == 0 )
		clip += "Melee";
	else if( r == 1 )
		clip += "Ranged";
	else
		clip += "Seige";		// sic, the board's own spelling
	return StringToInt( NPFlashText( board, clip, "txtScore" ), 0 );
}

function NPGwentSnapshot() : NPGwentSnap
{
	var s : NPGwentSnap;
	var flow, board, cm, rr, c0, c1, lead : CScriptedFlashObject;
	var cards : array< NPGwentCard >;
	var i, j, w : int;

	flow = NPGwentFlow();
	board = NPGwentBoard();
	cm = NPGwentCM();
	if( !flow || !board || !cm )
		return s;
	s.ok = true;
	s.phase = NPGwentState();
	c0 = NPGwentCtrl( 0 );
	c1 = NPGwentCtrl( 1 );
	s.myTurn = s.phase == "PlayerTurn" && flow.GetMemberFlashInt( "currentPlayer" ) == 0;
	if( c0 )
		s.mePassed = c0.GetMemberFlashInt( "currentRoundStatus" ) == 2;
	if( c1 )
		s.oppPassed = c1.GetMemberFlashInt( "currentRoundStatus" ) == 2;

	s.round = 1;
	s.myLives = 2;
	s.oppLives = 2;
	for( i = 0; i < 3; i += 1 )
	{
		rr = NPFlashAt( cm.GetMemberFlashObject( "roundResults" ), i );
		if( !rr || !rr.GetMemberFlashBool( "played" ) )
			continue;
		s.round += 1;
		w = rr.GetMemberFlashInt( "winningPlayer" );
		if( w != 0 )
			s.myLives -= 1;
		if( w != 1 )
			s.oppLives -= 1;
	}
	if( s.round > 3 )
		s.round = 3;

	for( i = 0; i < 3; i += 1 )
	{
		s.myRow.PushBack( NPGwentRowScore( board, 0, i ) );
		s.oppRow.PushBack( NPGwentRowScore( board, 1, i ) );
		s.myScore += s.myRow[i];
		s.oppScore += s.oppRow[i];
		cards = NPGwentCards( board, NPGwentRowHolder( 0, i, false ) );
		for( j = 0; j < cards.Size(); j += 1 )
		{
			s.mine.PushBack( cards[j] );
			s.mineRow.PushBack( i );
		}
		cards = NPGwentCards( board, NPGwentRowHolder( 1, i, false ) );
		for( j = 0; j < cards.Size(); j += 1 )
		{
			s.opp.PushBack( cards[j] );
			s.oppRowOf.PushBack( i );
		}
		cards = NPGwentCards( board, NPGwentRowHolder( 0, i, true ) );
		s.myHorn.PushBack( cards.Size() > 0 );
		cards = NPGwentCards( board, NPGwentRowHolder( 1, i, true ) );
		s.oppHorn.PushBack( cards.Size() > 0 );
	}
	s.hand = NPGwentCards( board, "mcP1Hand" );
	s.weather = NPGwentCards( board, "mcWeather" );
	s.grave = NPGwentCards( board, "mcP1Graveyard" );
	s.oppHand = StringToInt( NPFlashText( NPFlashAt( cm.GetMemberFlashObject( "playerRenderers" ), 1 ), "txtCardCount" ), -1 );

	cards = NPGwentCards( board, "mcP1LeaderHolder" );
	if( cards.Size() > 0 )
	{
		s.hasLeader = true;
		s.leader = cards[0];
		lead = board.GetMemberFlashObject( "mcP1LeaderHolder" );
		if( lead )
			lead = NPFlashAt( lead.GetMemberFlashObject( "cardSlotsList" ), 0 );
		if( lead )
			lead = lead.GetMemberFlashObject( "cardInstance" );
		if( lead )
			s.leaderReady = lead.GetMemberFlashBool( "canBeUsed" );
	}
	return s;
}

function NPGwentCardLine( c : NPGwentCard ) : string
{
	var cdef : SCardDefinition;
	var found : bool;
	var text : string;

	found = NPGwent().GetGwentCardByIndex( c.index, cdef );
	if( found )
		text = NPGwentCardText( cdef );
	else
		text = NPClean( c.title );
	if( found && NPGwentHas( c, 8 ) && c.power != cdef.power )
		text += " now " + IntToString( c.power );
	return text;
}

function NPGwentWeatherRows( s : NPGwentSnap ) : array< bool >
{
	var rows : array< bool >;
	var i : int;

	rows.PushBack( false );
	rows.PushBack( false );
	rows.PushBack( false );
	for( i = 0; i < s.weather.Size(); i += 1 )
	{
		if( NPGwentHasFx( s.weather[i], 23 ) )
			rows[0] = true;
		if( NPGwentHasFx( s.weather[i], 24 ) )
			rows[1] = true;
		if( NPGwentHasFx( s.weather[i], 25 ) )
			rows[2] = true;
	}
	return rows;
}

// The readout, one log line each; also fixes the h/b IDs the play commands use.
function NPGwentLines( p : CNeuroProbe, s : NPGwentSnap ) : array< string >
{
	var lines : array< string >;
	var rows : array< bool >;
	var cdef : SCardDefinition;
	var t : string;
	var i, r : int;
	var found : bool;

	t = "Round " + IntToString( s.round ) + ". Lives: Geralt " + IntToString( s.myLives ) + ", opponent " + IntToString( s.oppLives );
	t += ". Score: Geralt " + IntToString( s.myScore ) + " - opponent " + IntToString( s.oppScore );
	t += ". Cards in hand: Geralt " + IntToString( s.hand.Size() ) + ", opponent " + IntToString( s.oppHand ) + ".";
	if( s.phase == "Mulligan" )
		t += " Redraw phase: neuro_gwent_pick(h) sends card h back for a new one (2 at most), neuro_gwent_keep() keeps the hand.";
	else if( s.myTurn )
		t += " Geralt's turn.";
	else if( s.phase == "PlayerTurn" )
		t += " Opponent's turn.";
	if( s.mePassed )
		t += " Geralt passed.";
	if( s.oppPassed )
		t += " The opponent passed.";
	lines.PushBack( t );

	p.gwentHand.Clear();
	t = "Hand (neuro_gwent_play(h, row)):";
	for( i = 0; i < s.hand.Size(); i += 1 )
	{
		p.gwentHand.PushBack( s.hand[i].id );
		if( i > 0 )
			t += " /";
		t += " [h" + IntToString( i ) + "] " + NPGwentCardLine( s.hand[i] );
	}
	lines.PushBack( t );

	p.gwentMine.Clear();
	t = "Geralt's rows:";
	for( r = 0; r < 3; r += 1 )
	{
		if( r > 0 )
			t += " /";
		t += " " + NPGwentRowName( r ) + " " + IntToString( s.myRow[r] );
		if( s.myHorn[r] )
			t += " (horn)";
		t += ":";
		for( i = 0; i < s.mine.Size(); i += 1 )
		{
			if( s.mineRow[i] != r )
				continue;
			p.gwentMine.PushBack( s.mine[i].id );
			t += " [b" + IntToString( p.gwentMine.Size() - 1 ) + "] " + NPClean( s.mine[i].title ) + " " + IntToString( s.mine[i].power );
		}
	}
	lines.PushBack( t );

	t = "Opponent's rows:";
	for( r = 0; r < 3; r += 1 )
	{
		if( r > 0 )
			t += " /";
		t += " " + NPGwentRowName( r ) + " " + IntToString( s.oppRow[r] );
		if( s.oppHorn[r] )
			t += " (horn)";
		t += ":";
		for( i = 0; i < s.opp.Size(); i += 1 )
		{
			if( s.oppRowOf[i] == r )
				t += " " + NPClean( s.opp[i].title ) + " " + IntToString( s.opp[i].power );
		}
	}
	lines.PushBack( t );

	t = "";
	rows = NPGwentWeatherRows( s );
	for( r = 0; r < 3; r += 1 )
	{
		if( rows[r] )
			t += " " + NPGwentRowName( r );
	}
	if( t != "" )
		t = "Weather on the" + t + " rows (every non-hero unit there counts 1). ";
	if( s.hasLeader )
	{
		found = NPGwent().GetGwentCardByIndex( s.leader.index, cdef );
		if( found )
			t += "Leader: " + NPGwentLeaderText( p, cdef );
		if( s.leaderReady )
			t += " (unused: neuro_gwent_ability() uses it)";
		else
			t += " (used)";
	}
	if( t != "" )
		lines.PushBack( t );
	return lines;
}

function NPGwentGraveUnits( s : NPGwentSnap ) : int
{
	var i, n : int;

	for( i = 0; i < s.grave.Size(); i += 1 )
	{
		if( NPGwentIsUnitCard( s.grave[i] ) && !NPGwentHas( s.grave[i], 128 ) )
			n += 1;
	}
	return n;
}

// One tactical nudge for Neuro's turn (h numbers match the hand readout).
function NPGwentHint( s : NPGwentSnap ) : string
{
	var rows : array< bool >;
	var i, r, need, best, bestPow, pw, diff, spy, clearAt, hurt : int;
	var nilf, mustWin : bool;

	if( !s.ok )
		return "";
	if( s.phase == "Mulligan" )
		return "A good opening hand has spies, medics and strong units. Redraw a weak card with neuro_gwent_pick(h), or keep the hand with neuro_gwent_keep().";
	if( !s.myTurn || s.mePassed )
		return "";
	nilf = NPGwentSelected() == GwintFaction_Nilfgaard;
	mustWin = s.myLives == 1;
	diff = s.myScore - s.oppScore;
	rows = NPGwentWeatherRows( s );
	spy = -1;
	clearAt = -1;
	for( i = 0; i < s.hand.Size(); i += 1 )
	{
		if( spy < 0 && NPGwentHas( s.hand[i], 256 ) )
			spy = i;
		if( clearAt < 0 && NPGwentHasFx( s.hand[i], 30 ) )
			clearAt = i;
	}

	if( s.oppPassed )
	{
		if( diff > 0 || ( diff == 0 && nilf ) )
			return "The opponent passed and you're ahead: pass now (neuro_gwent_pass) - the round is yours and you keep your cards.";
		need = 1 - diff;
		if( nilf )
			need = -diff;
		best = -1;
		bestPow = 999;
		for( i = 0; i < s.hand.Size(); i += 1 )
		{
			if( !NPGwentIsUnitCard( s.hand[i] ) )
				continue;
			pw = s.hand[i].power;
			// weather on every row it can go in: a non-hero counts 1
			if( !NPGwentHas( s.hand[i], 128 ) && ( !NPGwentHas( s.hand[i], 1 ) || rows[0] ) && ( !NPGwentHas( s.hand[i], 2 ) || rows[1] ) && ( !NPGwentHas( s.hand[i], 4 ) || rows[2] ) )
				pw = 1;
			if( pw >= need && pw < bestPow )
			{
				best = i;
				bestPow = pw;
			}
		}
		if( best >= 0 )
			return "The opponent passed. You need " + IntToString( need ) + " more: [h" + IntToString( best ) + "] " + NPClean( s.hand[best].title ) + " (" + IntToString( bestPow ) + ") does it alone - play it, then pass.";
		if( mustWin )
			return "The opponent passed, you're " + IntToString( -diff ) + " behind and losing this round loses the match: play your strongest cards.";
		return "The opponent passed and no single card closes the " + IntToString( -diff ) + " point gap. Passing too saves your cards for the next round.";
	}

	if( spy >= 0 && s.round < 3 )
		return "Play the spy [h" + IntToString( spy ) + "] " + NPClean( s.hand[spy].title ) + " early: the opponent gets its points but you draw 2 cards.";

	if( clearAt >= 0 )
	{
		for( i = 0; i < s.mine.Size(); i += 1 )
		{
			r = s.mineRow[i];
			if( rows[r] && !NPGwentHas( s.mine[i], 128 ) )
				hurt += 1;
		}
		if( hurt >= 2 )
			return "Weather is flattening " + IntToString( hurt ) + " of your units: [h" + IntToString( clearAt ) + "] Clear Weather brings them back.";
	}

	if( s.round == 1 && diff <= -15 && s.hand.Size() <= s.oppHand )
		return "You're " + IntToString( -diff ) + " behind in round 1: passing now saves your cards for rounds 2 and 3.";
	if( s.oppLives == 1 && !mustWin && diff > 0 )
		return "You already won a round, so you don't need this one: if they start spending big cards, pass and keep yours for the last round.";
	if( diff >= 12 && s.hand.Size() <= s.oppHand )
		return "You're " + IntToString( diff ) + " ahead: passing now makes them spend cards to catch up.";
	if( mustWin )
		return "You lost a round already: you must win this one, so don't pass while behind.";
	if( s.hand.Size() > s.oppHand )
		return "You have more cards (" + IntToString( s.hand.Size() ) + " vs " + IntToString( s.oppHand ) + "): trade card for card and make them run out first.";
	return "Win rounds with as few cards as possible: play your cheapest useful unit and save heroes for when it counts.";
}

function NPGwentNudge( header : string )
{
	var p : CNeuroProbe;
	var s : NPGwentSnap;
	var lines : array< string >;
	var i : int;

	p = NeuroProbe();
	s = NPGwentSnapshot();
	if( !s.ok )
	{
		p.Notify( "gwent: no Gwent match is open" );
		return;
	}
	lines = NPGwentLines( p, s );
	for( i = 0; i < lines.Size(); i += 1 )
	{
		if( i == 0 )
			p.Notify( header + ". " + lines[i] );
		else
			p.Notify( lines[i] );
	}
}

// Turn/round sounds are the only events Flash sends during a match.
function NPGwentOnSound( snd : string )
{
	var s : NPGwentSnap;

	NPGwentTick();
	if( snd == "gui_gwint_your_turn" )
		NPGwentNudge( "Gwent: your turn" );
	else if( snd == "gui_gwint_draw_2" )
		NPGwentNudge( "Gwent: the match starts - here is your opening hand" );
	else if( snd == "gui_gwint_turn_passed" )
	{
		s = NPGwentSnapshot();
		if( s.oppPassed && !s.mePassed )
			NeuroProbe().Notify( "Gwent: the opponent passed at " + IntToString( s.oppScore ) + " (you have " + IntToString( s.myScore ) + ")" );
	}
	else if( snd == "gui_gwint_clash_victory" )
		NeuroProbe().Notify( "Gwent: Geralt won the round" );
	else if( snd == "gui_gwint_clash_defeat" )
		NeuroProbe().Notify( "Gwent: Geralt lost the round - he has to win the next one" );
	else if( snd == "gui_gwint_round_draw" )
		NeuroProbe().Notify( "Gwent: the round was a draw - both lose a life" );
}

@wrapMethod(CR4MenuBase)
function OnPlaySoundEvent( soundName : string )
{
	wrappedMethod( soundName );
	if( (CR4GwintGameMenu)this )
	{
		if( StrBeginsWith( soundName, "gui_gwint_" ) )
			NPGwentOnSound( soundName );
		else
			NPGwentTick();		// any UI sound is a chance to put a picked-up card down
	}
}

// A move takes two Flash frames: pick the card now, put it down on the next tick.
function NPGwentStart( p : CNeuroProbe, c : NPGwentCard, holder : string, target : int, desc : string )
{
	var board, hand : CScriptedFlashObject;
	var tap : CScriptedFlashFunction;

	board = NPGwentBoard();
	if( board )
		hand = board.GetMemberFlashObject( "mcP1Hand" );
	if( !hand )
		return;
	hand.SetMemberFlashInt( "selectedCardIdx", c.slot );
	tap = hand.GetMemberFlashFunction( "handleTapOrLeftClick" );
	if( tap )
		tap.InvokeSelf();
	if( holder == "confirm" )
		p.pressKey = "enter";
	p.gwentPendAt = p.WallNow();
	p.gwentPendHolder = holder;
	p.gwentPendTarget = target;
	p.gwentPendTries = 0;
	p.gwentPendText = desc;
	p.Notify( "Playing " + desc + " (it lands on the board in a moment)" );
}

// Called by neuro_menu_tick (the bridge's job while a menu is open), by every gwent command
// and on menu sounds.
function NPGwentTick()
{
	var p : CNeuroProbe;
	var board, holder, c0 : CScriptedFlashObject;
	var tap : CScriptedFlashFunction;
	var cards : array< NPGwentCard >;
	var i, idx : int;

	p = NeuroProbe();
	NPGwentDialogTick( p );
	if( p.gwentPendHolder == "" )
		return;
	board = NPGwentBoard();
	c0 = NPGwentCtrl( 0 );
	if( !board || !c0 )
	{
		p.gwentPendHolder = "";
		return;
	}
	if( !c0.GetMemberFlashObject( "transactionCard" ) )
	{
		if( p.gwentPendTries > 0 )
			p.Notify( "Played " + p.gwentPendText );
		else
			p.Notify( "gwent: " + p.gwentPendText + " wasn't picked up, try again" );
		p.gwentPendHolder = "";
		return;
	}
	if( p.gwentPendHolder == "confirm" )
	{
		if( p.WallNow() - p.gwentPendAt > 8.0 )
		{
			p.Notify( "gwent: " + p.gwentPendText + " is still waiting for its confirm (Enter applies, Esc puts it back)" );
			p.gwentPendHolder = "";
		}
		else
			p.gwentPendTries = 1;		// so the "Played" message follows once it lands
		return;
	}
	if( p.gwentPendTries >= 30 )
	{
		p.Notify( "gwent: " + p.gwentPendText + " got stuck (Esc puts the card back)" );
		p.gwentPendHolder = "";
		return;
	}
	idx = -1;
	if( p.gwentPendTarget >= 0 )
	{
		cards = NPGwentCards( board, p.gwentPendHolder );
		for( i = 0; i < cards.Size(); i += 1 )
		{
			if( cards[i].id == p.gwentPendTarget )
				idx = cards[i].slot;
		}
	}
	if( p.gwentPendHolder == "confirm" )
		holder = NULL;
	else
		holder = board.GetMemberFlashObject( p.gwentPendHolder );
	if( holder )
	{
		holder.SetMemberFlashInt( "selectedCardIdx", idx );	// -1: the row itself
		tap = holder.GetMemberFlashFunction( "handleTapOrLeftClick" );
		if( tap )
			tap.InvokeSelf();
	}
	p.gwentPendTries += 1;
}

function NPGwentCanAct( p : CNeuroProbe, s : NPGwentSnap ) : string
{
	var c0 : CScriptedFlashObject;

	if( !s.ok )
		return "no Gwent match is open";
	if( s.phase == "Mulligan" )
		return "first finish the redraw: neuro_gwent_pick(h) or neuro_gwent_keep()";
	if( !s.myTurn )
		return "it's not Geralt's turn";
	if( s.mePassed )
		return "Geralt already passed this round";
	if( p.gwentPendHolder != "" )
		return "the last card is still being played";
	c0 = NPGwentCtrl( 0 );
	if( c0 && c0.GetMemberFlashObject( "transactionCard" ) )
		return "a card is already picked up (Esc puts it back)";
	return "";
}

function NPGwentHandAt( p : CNeuroProbe, s : NPGwentSnap, h : int ) : int
{
	var i : int;

	if( h < 0 || h >= p.gwentHand.Size() )
		return -1;
	for( i = 0; i < s.hand.Size(); i += 1 )
	{
		if( s.hand[i].id == p.gwentHand[h] )
			return i;
	}
	return -1;
}

// neuro_gwent_play(h) / neuro_gwent_play(h, close|ranged|siege) for agile units and horns
exec function neuro_gwent_play( h : int, optional row : name )
{
	var p : CNeuroProbe;
	var s : NPGwentSnap;
	var c : NPGwentCard;
	var why, holder, desc : string;
	var i, r, rows, side : int;

	p = NeuroProbe();
	NPGwentTick();
	s = NPGwentSnapshot();
	why = NPGwentCanAct( p, s );
	if( why == "" )
	{
		i = NPGwentHandAt( p, s, h );
		if( i < 0 )
			why = "no card h" + IntToString( h ) + " in the hand now, neuro_gwent_board() lists it";
	}
	if( why == "" )
	{
		c = s.hand[i];
		desc = NPClean( c.title );
		r = NPGwentRowOf( row );
		if( NPGwentHas( c, 16384 ) )
			why = "the leader isn't played from the hand: neuro_gwent_ability() uses its ability";
		else if( NPGwentHas( c, 2048 ) )
			holder = "confirm";		// Scorch: tapped into the confirm view, the bridge presses Enter
		else if( NPGwentHasFx( c, 26 ) )
			why = "a decoy swaps with one of your cards: neuro_gwent_decoy(h, b)";
		else if( NPGwentHas( c, 16 ) )
			holder = "mcWeather";
		else if( NPGwentHas( c, 64 ) )
		{
			if( r < 0 )
				why = "say which row gets the horn: close, ranged or siege";
			else if( s.myHorn[r] )
				why = "the " + NPGwentRowName( r ) + " row already has a horn";
			else
			{
				holder = NPGwentRowHolder( 0, r, true );
				desc += " on the " + NPGwentRowName( r ) + " row";
			}
		}
		else if( NPGwentHas( c, 8 ) )
		{
			rows = c.types & 7;
			if( r < 0 )
			{
				if( rows == 1 )
					r = 0;
				else if( rows == 2 )
					r = 1;
				else if( rows == 4 )
					r = 2;
				else
					why = desc + " fits more than one row: add close or ranged";
			}
			else if( ( r == 0 && ( rows & 1 ) == 0 ) || ( r == 1 && ( rows & 2 ) == 0 ) || ( r == 2 && ( rows & 4 ) == 0 ) )
				why = desc + " can't go in the " + NPGwentRowName( r ) + " row";
			if( why == "" )
			{
				side = 0;
				if( NPGwentHas( c, 256 ) )
					side = 1;		// spies go on the opponent's side
				holder = NPGwentRowHolder( side, r, false );
				desc += " to the " + NPGwentRowName( r ) + " row";
				if( side == 1 )
					desc += " (spy, opponent's side)";
			}
		}
		else
			why = "the mod doesn't know where " + desc + " goes";
	}
	if( why != "" )
	{
		p.Notify( "gwent: " + why );
		return;
	}
	NPGwentStart( p, c, holder, -1, desc );
}

// Decoy: take back one of Geralt's board cards (b number from the readout) and leave the decoy there.
exec function neuro_gwent_decoy( h : int, b : int )
{
	var p : CNeuroProbe;
	var s : NPGwentSnap;
	var why : string;
	var i, j, k : int;

	p = NeuroProbe();
	NPGwentTick();
	s = NPGwentSnapshot();
	why = NPGwentCanAct( p, s );
	i = -1;
	k = -1;
	if( why == "" )
	{
		i = NPGwentHandAt( p, s, h );
		if( i < 0 || !NPGwentHasFx( s.hand[i], 26 ) )
			why = "h" + IntToString( h ) + " isn't a decoy in your hand";
	}
	if( why == "" && b >= 0 && b < p.gwentMine.Size() )
	{
		for( j = 0; j < s.mine.Size(); j += 1 )
		{
			if( s.mine[j].id == p.gwentMine[b] )
				k = j;
		}
	}
	if( why == "" && k < 0 )
		why = "no board card b" + IntToString( b ) + ", neuro_gwent_board() lists them";
	if( why == "" && NPGwentHas( s.mine[k], 128 ) )
		why = "heroes can't be taken back with a decoy";
	if( why != "" )
	{
		p.Notify( "gwent: " + why );
		return;
	}
	NPGwentStart( p, s.hand[i], NPGwentRowHolder( 0, s.mineRow[k], false ), s.mine[k].id, "a decoy for " + NPClean( s.mine[k].title ) );
}

exec function neuro_gwent_pass()
{
	var p : CNeuroProbe;
	var s : NPGwentSnap;
	var c0 : CScriptedFlashObject;
	var fn : CScriptedFlashFunction;
	var why : string;

	p = NeuroProbe();
	NPGwentTick();
	s = NPGwentSnapshot();
	why = NPGwentCanAct( p, s );
	c0 = NPGwentCtrl( 0 );
	if( why == "" && c0 )
		fn = c0.GetMemberFlashFunction( "skipTurn" );
	if( why == "" && !fn )
		why = "can't pass right now";
	if( why != "" )
	{
		p.Notify( "gwent: " + why );
		return;
	}
	fn.InvokeSelf();
	p.Notify( "Geralt passes at " + IntToString( s.myScore ) + " (opponent " + IntToString( s.oppScore ) + ")" );
}

// Keep the starting hand (redrawing chosen cards needs key presses the mod can't send yet).
exec function neuro_gwent_keep()
{
	var flow, dlg, sm, c : CScriptedFlashObject;
	var fn : CScriptedFlashFunction;
	var i : int;

	flow = NPGwentFlow();
	if( !flow || NPGwentState() != "Mulligan" )
	{
		NeuroProbe().Notify( "gwent: keeping the hand only works in the redraw at the start" );
		return;
	}
	dlg = flow.GetMemberFlashObject( "mcChoiceDialog" );
	if( dlg )
		fn = dlg.GetMemberFlashFunction( "hideDialog" );
	if( fn )
		fn.InvokeSelf();
	sm = flow.GetMemberFlashObject( "stateMachine" );
	fn = NULL;
	if( sm )
		fn = sm.GetMemberFlashFunction( "ChangeState" );
	if( fn )
		fn.InvokeSelfOneArg( FlashArgString( "RoundStart" ) );
	flow.SetMemberFlashBool( "gameStarted", true );
	for( i = 0; i < 2; i += 1 )
	{
		c = NPGwentCtrl( i );
		if( c )
			c.SetMemberFlashBool( "cardZoomEnabled", true );
	}
	NeuroProbe().Notify( "Geralt keeps his starting hand" );
}

exec function neuro_gwent_board()
{
	NPGwentTick();
	NPGwentNudge( "Gwent board" );
}

// Hint checks on made-up boards (run by neuro_selftest).
function NPGwentSelfTest() : string
{
	var s : NPGwentSnap;
	var ves, treb, frost : NPGwentCard;
	var tip, fails : string;

	ves.power = 5;
	ves.types = 9;		// unit, close
	ves.title = "Ves";
	treb.power = 6;
	treb.types = 12;	// unit, siege
	treb.title = "Trebuchet";
	frost.types = 16;
	frost.effects.PushBack( 23 );
	s.ok = true;
	s.phase = "PlayerTurn";
	s.myTurn = true;
	s.oppPassed = true;
	s.round = 1;
	s.myLives = 2;
	s.oppLives = 2;
	s.myScore = 8;
	s.oppScore = 12;
	s.hand.PushBack( ves );
	s.hand.PushBack( treb );
	tip = NPGwentHint( s );
	if( StrFindFirst( tip, "[h0]" ) < 0 )
		fails += " no weather: expected Ves (" + tip + ")";
	s.weather.PushBack( frost );
	tip = NPGwentHint( s );
	if( StrFindFirst( tip, "[h1]" ) < 0 )
		fails += " frost: expected Trebuchet (" + tip + ")";
	s.myScore = 13;
	tip = NPGwentHint( s );
	if( StrFindFirst( tip, "pass now" ) < 0 )
		fails += " ahead: expected a pass (" + tip + ")";
	if( fails == "" )
		return "Gwent hint selftest passed (3 boards)";
	return "GWENT HINT SELFTEST FAILED:" + fails;
}

// ------------------------------------------------------------------ card choice dialog
// The game's pick-a-card window (the opening redraw, a medic's revive, some leaders). Only public
// Flash members work from script (private ones read as defaults, private functions aren't found),
// and calls take scalars only, so its accept can't be called: the mod moves the window's selection
// through the public selectedIndex and the bridge presses Enter once (state line press=enter).

@addField(CNeuroProbe) public var gwentDlgTold : bool;
@addField(CNeuroProbe) public var gwentPendAt : float;		// real time a play started (confirm view: waits for the bridge's Enter)

// The open choice window, or NULL.
function NPGwentDialog() : CScriptedFlashObject
{
	var flow, dlg : CScriptedFlashObject;

	flow = NPGwentFlow();
	if( !flow )
		return NULL;
	dlg = flow.GetMemberFlashObject( "mcChoiceDialog" );
	if( !dlg || !dlg.GetMemberFlashBool( "visible" ) )
		return NULL;
	return dlg;
}

// The cards on offer, in the window's order. In the redraw the window's data goes stale after a
// swap (the slot shows the new card, the data still the old one), but its order is the hand's,
// so the hand gives the names; other windows get fresh data each time they open.
function NPGwentChoiceTitles( dlg : CScriptedFlashObject ) : array< string >
{
	var car, o, tpl, inst : CScriptedFlashObject;
	var data : CScriptedFlashArray;
	var cdef : SCardDefinition;
	var s : NPGwentSnap;
	var res : array< string >;
	var i : int;
	var t : string;

	if( !dlg )
		return res;
	if( NPGwentState() == "Mulligan" )
	{
		s = NPGwentSnapshot();
		for( i = 0; i < s.hand.Size(); i += 1 )
			res.PushBack( NPGwentCardLine( s.hand[i] ) );
		return res;
	}
	car = dlg.GetMemberFlashObject( "cardsCarousel" );
	if( car )
		data = car.GetMemberFlashArray( "data" );
	if( !data )
		return res;
	for( i = 0; i < data.GetLength() && i < 40; i += 1 )
	{
		t = "";
		o = data.GetElementFlashObject( i );
		if( o )
		{
			tpl = o.GetMemberFlashObject( "templateRef" );
			inst = o.GetMemberFlashObject( "cardInstance" );
			if( !tpl && inst )
				tpl = inst.GetMemberFlashObject( "templateRef" );
			if( tpl )
				t = NPClean( tpl.GetMemberFlashString( "title" ) ) + " " + IntToString( tpl.GetMemberFlashInt( "power" ) );
		}
		else if( NPGwent().GetGwentCardByIndex( data.GetElementFlashInt( i ), cdef ) )
			t = NPGwentCardText( cdef );
		if( t == "" )
			t = "?";
		res.PushBack( t );
	}
	return res;
}

function NPGwentChoicesText( dlg : CScriptedFlashObject ) : string
{
	var titles : array< string >;
	var i : int;
	var t : string;

	titles = NPGwentChoiceTitles( dlg );
	t = NPFlashText( dlg, "txtCarouselMessage" );
	if( t == "" )
		t = "Choose a card";
	t += ":";
	for( i = 0; i < titles.Size(); i += 1 )
		t += "<br>[c" + IntToString( i ) + "] " + titles[i];
	return t;
}

// Called from NPGwentTick: a window opening mid-match (medic, leader) is announced once.
function NPGwentDialogTick( p : CNeuroProbe )
{
	var dlg : CScriptedFlashObject;

	dlg = NPGwentDialog();
	if( dlg && NPGwentState() != "Mulligan" )
	{
		if( !p.gwentDlgTold )
		{
			p.gwentDlgTold = true;
			p.Notify( "Gwent: " + NPGwentChoicesText( dlg ) + "<br>neuro_gwent_pick(c) chooses one" );
		}
	}
	else
		p.gwentDlgTold = false;
}

// neuro_gwent_choices: what the open pick-a-card window offers, numbered c0, c1, ...
exec function neuro_gwent_choices()
{
	var dlg : CScriptedFlashObject;

	dlg = NPGwentDialog();
	if( !dlg )
		NeuroProbe().Notify( "gwent: no card choice is open" );
	else
		NeuroProbe().Notify( NPGwentChoicesText( dlg ) + "<br>neuro_gwent_pick(c) chooses one" );
}

// neuro_gwent_pick(c): choose card c in the open window (in the redraw: send card c back; c is
// the hand number there).
exec function neuro_gwent_pick( c : int )
{
	var p : CNeuroProbe;
	var dlg, car : CScriptedFlashObject;
	var titles : array< string >;

	p = NeuroProbe();
	dlg = NPGwentDialog();
	if( !dlg )
	{
		p.Notify( "gwent: no card choice is open" );
		return;
	}
	titles = NPGwentChoiceTitles( dlg );
	if( c < 0 || c >= titles.Size() )
	{
		p.Notify( "gwent: no c" + IntToString( c ) + " (" + IntToString( titles.Size() ) + " cards on offer)" );
		return;
	}
	car = dlg.GetMemberFlashObject( "cardsCarousel" );
	if( !car )
	{
		p.Notify( "gwent: the card window has no list" );
		return;
	}
	car.SetMemberFlashInt( "selectedIndex", c );
	if( car.GetMemberFlashInt( "selectedIndex" ) != c )
	{
		p.Notify( "gwent: couldn't select c" + IntToString( c ) );
		return;
	}
	p.pressKey = "enter";		// the bridge confirms it (the window's own accept is private)
	if( NPGwentState() == "Mulligan" )
		p.Notify( "Redrawing " + titles[c] + " (it goes back into the deck)" );
	else
		p.Notify( "Picked " + titles[c] );
}

// neuro_gwent_ability: use the leader's once-a-match ability (tap it, the bridge confirms with Enter).
exec function neuro_gwent_ability()
{
	var p : CNeuroProbe;
	var s : NPGwentSnap;
	var board, lead : CScriptedFlashObject;
	var tap : CScriptedFlashFunction;
	var why : string;

	p = NeuroProbe();
	NPGwentTick();
	s = NPGwentSnapshot();
	why = NPGwentCanAct( p, s );
	if( why == "" && !s.hasLeader )
		why = "Geralt has no leader card";
	else if( why == "" && !s.leaderReady )
		why = "the leader's ability is used up (or can't be used right now)";
	if( why != "" )
	{
		p.Notify( "gwent: " + why );
		return;
	}
	board = NPGwentBoard();
	if( board )
		lead = board.GetMemberFlashObject( "mcP1LeaderHolder" );
	if( lead )
	{
		lead.SetMemberFlashInt( "selectedCardIdx", 0 );
		tap = lead.GetMemberFlashFunction( "handleTapOrLeftClick" );
	}
	if( !tap )
	{
		p.Notify( "gwent: couldn't reach the leader card" );
		return;
	}
	tap.InvokeSelf();
	p.pressKey = "enter";
	p.gwentPendAt = p.WallNow();
	p.gwentPendHolder = "confirm";
	p.gwentPendTarget = -1;
	p.gwentPendTries = 0;
	p.gwentPendText = "the leader's ability";
	p.Notify( "Using the leader's ability" );
}

// neuro_gwent_hint: a tip for the current board, only when she asks (it used to come with every update).
exec function neuro_gwent_hint()
{
	var s : NPGwentSnap;
	var tip : string;

	s = NPGwentSnapshot();
	if( !s.ok )
	{
		NeuroProbe().Notify( "gwent: no Gwent match is open" );
		return;
	}
	tip = NPGwentHint( s );
	if( tip == "" )
		tip = "nothing to suggest right now";
	NeuroProbe().Notify( "Hint: " + tip );
}
