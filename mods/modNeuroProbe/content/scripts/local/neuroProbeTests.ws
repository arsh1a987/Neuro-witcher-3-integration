// =============================================================================
// Neuro Probe - test-only commands: open the dialogue sliders outside a quest scene.
// Safe to delete; nothing else uses this file.
// =============================================================================

function NPTestDialogModule() : CR4HudModuleDialog
{
	var hud : CR4ScriptedHud;

	hud = (CR4ScriptedHud)theGame.GetHud();
	if( !hud )
		return NULL;
	return (CR4HudModuleDialog)hud.GetHudModule( "DialogModule" );
}

// A rn from an active quest that pays gold (for the bet and contract sliders).
function NPTestGoldReward() : name
{
	var manager : CWitcherJournalManager;
	var entries : array< CJournalBase >;
	var rewards : array< name >;
	var q : CJournalQuest;
	var rewrd : SReward;
	var i, j : int;
	var found : bool;

	manager = theGame.GetJournalManager();
	manager.GetActivatedOfType( 'CJournalQuest', entries );
	for( i = 0; i < entries.Size(); i += 1 )
	{
		q = (CJournalQuest)entries[i];
		if( q )
		{
			rewards = manager.GetQuestRewards( q );
			for( j = 0; j < rewards.Size(); j += 1 )
			{
				found = theGame.GetReward( rewards[j], rewrd );
				if( found && rewrd.gold > 0 )
					return rewards[j];
			}
		}
	}
	return '';
}

// neuro_test_popup(price | contract | bet)
exec function neuro_test_popup( kind : name )
{
	var module : CR4HudModuleDialog;
	var rn : name;
	var rewrd : SReward;

	module = NPTestDialogModule();
	if( !module )
	{
		NeuroProbe().Notify( "test: no dialogue module" );
		return;
	}
	if( kind == 'price' )
	{
		FactsSet( "neuro_test_price", 300 );
		module.OpenLowerPriceNegotiationPopup( "neuro_test_price", 0.8, 0.5 );
		return;
	}
	rn = NPTestGoldReward();
	if( rn == '' )
	{
		NeuroProbe().Notify( "test: no active quest rn with gold" );
		return;
	}
	theGame.GetReward( rn, rewrd );
	NeuroProbe().Notify( "test: using rn " + NameToString( rn ) + " (" + IntToString( rewrd.gold ) + " gold)" );
	if( kind == 'bet' )
		module.OpenBetPopup( rn, 0 );
	else
		module.OpenMonsterHuntNegotiationPopup( rn, rewrd.gold, false, false );
}

// Undo what a test haggle/bet did to that quest rn.
exec function neuro_test_popup_reset()
{
	var rn : name;

	rn = NPTestGoldReward();
	if( rn != '' )
		thePlayer.SetRewardMultiplier( rn, 1.0 );
	FactsRemove( "neuro_test_price" );
	NeuroProbe().Notify( "test: rn multiplier reset for " + NameToString( rn ) );
}

// Simulate Geralt dying to enemy <id> (from neuro_combat) without the real death screen.
exec function neuro_test_death( id : int )
{
	var p : CNeuroProbe;

	p = NeuroProbe();
	if( id < 0 || id >= p.known.Size() )
	{
		p.Notify( "test: unknown id" );
		return;
	}
	p.defeatNoted = false;
	p.OnGeraltDied( (CGameplayEntity)p.known[id] );
}

// Simulate the respawn after loading a save.
exec function neuro_test_respawn()
{
	NeuroProbe().OnPlayerSpawned();
}

// List the distinct map pin types in this world (known ones and all).
exec function neuro_test_pintypes()
{
	var mgr : CCommonMapManager;
	var pins : array< SCommonMapPinInstance >;
	var types : array< name >;
	var i : int;
	var text : string;

	mgr = theGame.GetCommonMapManager();
	pins = mgr.GetMapPinInstances( theGame.GetWorld().GetDepotPath() );
	for( i = 0; i < pins.Size(); i += 1 )
	{
		if( !types.Contains( pins[i].type ) )
		{
			types.PushBack( pins[i].type );
			text += NameToString( pins[i].type ) + "/" + NameToString( pins[i].visibleType ) + "(" + NPBool( pins[i].isKnown ) + ") ";
		}
	}
	NeuroProbe().Notify( "pin types: " + text );
}

// Test-only peace: hostiles within 60 m stop treating Geralt as an enemy (re-applied every
// second by the probe while it's on, until the game closes; never saved). neuro_test_peace(false) puts them back.
function NPTestCalm( calm : bool )
{
	var actors : array< CActor >;
	var i : int;

	actors = GetActorsInRange( thePlayer, 60.0, 100, '', true );
	for( i = 0; i < actors.Size(); i += 1 )
	{
		if( actors[i] == thePlayer || !actors[i].IsAlive() )
			continue;
		if( calm && actors[i].GetAttitude( thePlayer ) == AIA_Hostile )
			actors[i].SetTemporaryAttitudeGroup( 'friendly_to_player', AGP_Default );
		else if( !calm )
			actors[i].ResetTemporaryAttitudeGroup( AGP_Default );
	}
}

exec function neuro_test_peace( on : bool )
{
	var p : CNeuroProbe;

	p = NeuroProbe();
	p.testPeace = on;		// a probe field, not a fact: facts are written into save files
	NPTestCalm( on );
	p.Notify( "Test peace mode: " + NPBool( on ) );
}

// Does the horse's road query work on Geralt? Bends the direction to the quest pin onto a road.
exec function neuro_test_road( optional reach : float )
{
	var mac : CMovingAgentComponent;
	var pos, dir, dir2 : Vector;
	var label : string;
	var onRoad, adj : bool;
	var r : float;

	r = reach;
	if( r <= 0 )
		r = 25.0;
	mac = thePlayer.GetMovingAgentComponent();
	if( !NeuroProbe().FindHighlightedQuestPin( pos, label ) )
		pos = thePlayer.GetWorldPosition() + thePlayer.GetHeadingVector() * 100.0;
	dir = VecNormalize2D( pos - thePlayer.GetWorldPosition() );
	dir2 = dir;
	onRoad = mac.StartRoadFollowing( 5.0, 60.0, r, dir2 );
	mac.ResetRoadFollowing();
	NeuroProbe().Notify( "road test: onRoad=" + NPBool( onRoad ) + " goalHeading=" + FloatToStringPrec( VecHeading( dir ), 0 ) + " roadHeading=" + FloatToStringPrec( VecHeading( dir2 ), 0 ) );
	dir2 = dir;
	adj = mac.AdjustRequestedMovementDirectionNavMesh( dir2, 5.0, 90.0, 10, 6, dir );
	NeuroProbe().Notify( "avoid test: ok=" + NPBool( adj ) + " adjustedHeading=" + FloatToStringPrec( VecHeading( dir2 ), 0 ) );
}

// Exercise the TW3SE world.walk guard from flat ground before testing direct navigation.
exec function neuro_test_world_walk( optional metres : float )
{
	var startPos, endPos : Vector;
	var distance : float;
	var check : string;

	distance = metres;
	if( distance <= 0.0 )
		distance = 5.0;
	startPos = thePlayer.GetWorldPosition();
	endPos = startPos + thePlayer.GetHeadingVector() * distance;
	check = NPTW3SEWalkCheck( startPos, endPos );
	if( check == "yes" )
		NeuroProbe().Notify( "TW3SE world.walk: " + FloatToStringPrec( distance, 1 ) + " m ahead is walkable, a short walk there would go direct" );
	else if( StrBeginsWith( check, "no" ) )
		NeuroProbe().Notify( "TW3SE world.walk said " + check + ": a short walk there would skip the direct route" );
	else
		NeuroProbe().Notify( "TW3SE world.walk query failed (" + check + "): no walk would go direct" );
}

// Where is the quest pin, and is it walkable?
exec function neuro_test_pin()
{
	var p : CNeuroProbe;
	var pos, snapped, me : Vector;
	var label : string;
	var z : float;
	var onMesh : bool;

	p = NeuroProbe();
	if( !p.FindHighlightedQuestPin( pos, label ) )
	{
		p.Notify( "test: no quest pin" );
		return;
	}
	me = thePlayer.GetWorldPosition();
	onMesh = theGame.GetWorld().NavigationComputeZ( pos, pos.Z - 4.0, pos.Z + 4.0, z );
	snapped = p.SnapToWalkable( pos );
	p.Notify( "test pin: dist=" + FloatToStringPrec( VecDistance2D( me, pos ), 1 ) + " pinZ=" + FloatToStringPrec( pos.Z, 1 ) + " meZ=" + FloatToStringPrec( me.Z, 1 ) + " onMesh=" + NPBool( onMesh ) + " meshZ=" + FloatToStringPrec( z, 1 ) + " water=" + FloatToStringPrec( theGame.GetWorld().GetWaterDepth( pos, true ), 1 ) + " snapMove=" + FloatToStringPrec( VecDistance2D( snapped, pos ), 1 ) );
}

@addField(CNeuroProbe)
public var testPeace : bool;

@addField(CNeuroProbe)
public var lastPeace : float;

@wrapMethod(CNeuroProbe)
function CombatTick()
{
	wrappedMethod();
	if( this.testPeace && this.Now() - this.lastPeace > 1.0 )
	{
		this.lastPeace = this.Now();
		NPTestCalm( true );
	}
}

exec function neuro_test_interact()
{
	var ents : array< CGameplayEntity >;
	var comps : array< CComponent >;
	var ic : CInteractionComponent;
	var e : CGameplayEntity;
	var i, k : int;
	var kind, action : string;

	var found : bool;
	var cont : W3Container;
	var board : W3NoticeBoard;
	var ft : W3FastTravelEntity;
	var pl : CR4Player;

	FindGameplayEntitiesInRange( ents, thePlayer, 3.0, 20 );
	for( i = 0; i < ents.Size(); i += 1 )
	{
		pl = (CR4Player)ents[i];
		comps = ents[i].GetComponentsByClassName( 'CInteractionComponent' );
		for( k = 0; k < comps.Size(); k += 1 )
		{
			ic = (CInteractionComponent)comps[k];
			if( !found && !pl && ic && ic.IsEnabled() )
			{
				e = ents[i];
				action = ic.GetActionName();
				found = true;
			}
		}
	}
	if( !found )
	{
		NeuroProbe().Notify( "test_interact: nothing to interact with within 3 m" );
		return;
	}
	// OnInteraction exists per class (scripted ones), not on CGameplayEntity: cast first
	cont = (W3Container)e;
	board = (W3NoticeBoard)e;
	ft = (W3FastTravelEntity)e;
	kind = "native only (needs the key press; NPCs: StartTalk)";
	if( cont )
		kind = "container (script)";
	else if( board )
		kind = "notice board (script)";
	else if( ft )
		kind = "signpost (script)";
	NeuroProbe().Notify( "test_interact: '" + NPClean( e.GetDisplayName() ) + "' action '" + action + "': " + kind );
	if( cont )
		cont.OnInteraction( action, thePlayer );
	else if( board )
		board.OnInteraction( action, thePlayer );
	else if( ft )
		ft.OnInteraction( action, thePlayer );
}

// Self-check for notification coalescing: three of one kind leave only the newest queued.
exec function neuro_test_coalesce()
{
	var p : CNeuroProbe;
	var i, n, last : int;

	p = NeuroProbe();
	p.Notify( "coalesce test 1", false, 'cotest' );
	p.Notify( "coalesce test 2", false, 'cotest' );
	p.Notify( "coalesce test 3", false, 'cotest' );
	last = -1;
	for( i = 0; i < p.outKind.Size(); i += 1 )
	{
		if( p.outKind[i] == 'cotest' )
		{
			n += 1;
			last = i;
		}
	}
	if( n != 1 || p.outKind.Size() != p.outSeq.Size() )
		p.Notify( "coalesce selftest FAIL: " + IntToString( n ) + " of the kind queued" );
	else if( p.outText[last] != "coalesce test 3" )
		p.Notify( "coalesce selftest FAIL: kept " + p.outText[last] );
	else
		p.Notify( "coalesce selftest PASS" );
}

// Probe: the Gwent choice window through public members only (private ones read as defaults).
exec function neuro_gwent_dialog()
{
	var flow, dlg, car, o, tpl, inst : CScriptedFlashObject;
	var data : CScriptedFlashArray;
	var t : string;
	var i : int;

	flow = NPGwentFlow();
	if( !flow )
	{
		NeuroProbe().Notify( "probe: no gwent game" );
		return;
	}
	dlg = flow.GetMemberFlashObject( "mcChoiceDialog" );
	t = "probe: state " + NPGwentState() + ", dialog " + NPBool( dlg );
	if( dlg )
	{
		t += ", visible " + NPBool( dlg.GetMemberFlashBool( "visible" ) ) + ", msg '" + NPFlashText( dlg, "txtCarouselMessage" ) + "'";
		car = dlg.GetMemberFlashObject( "cardsCarousel" );
		if( car )
		{
			t += ", selectedIndex " + IntToString( car.GetMemberFlashInt( "selectedIndex" ) ) + ", selectedColumn " + IntToString( car.GetMemberFlashInt( "selectedColumn" ) );
			data = car.GetMemberFlashArray( "data" );
			if( data )
			{
				t += ", data " + IntToString( data.GetLength() );
				for( i = 0; i < data.GetLength() && i < 12; i += 1 )
				{
					o = data.GetElementFlashObject( i );
					t += "<br>  [" + IntToString( i ) + "] ";
					if( !o )
						continue;
					tpl = o.GetMemberFlashObject( "templateRef" );
					inst = o.GetMemberFlashObject( "cardInstance" );
					if( !tpl && inst )
						tpl = inst.GetMemberFlashObject( "templateRef" );
					if( tpl )
						t += tpl.GetMemberFlashString( "title" ) + " " + IntToString( tpl.GetMemberFlashInt( "power" ) );
					t += " id " + IntToString( o.GetMemberFlashInt( "instanceId" ) ) + " tid " + IntToString( o.GetMemberFlashInt( "templateId" ) );
				}
			}
			else
				t += ", no data array";
		}
	}
	NeuroProbe().Notify( t );
}

// Probe: move the choice window's selection to n through the public setter.
exec function neuro_gwent_sel( n : int )
{
	var flow, dlg, car : CScriptedFlashObject;

	flow = NPGwentFlow();
	if( flow )
		dlg = flow.GetMemberFlashObject( "mcChoiceDialog" );
	if( dlg )
		car = dlg.GetMemberFlashObject( "cardsCarousel" );
	if( !car )
	{
		NeuroProbe().Notify( "probe: no carousel" );
		return;
	}
	car.SetMemberFlashInt( "selectedIndex", n );
	NeuroProbe().Notify( "probe: set selectedIndex " + IntToString( n ) + ", reads back " + IntToString( car.GetMemberFlashInt( "selectedIndex" ) ) );
}

// Dev: Gwent cards whose name or title contains <text>: index, name, type bits, effects.
exec function neuro_test_gwent_find( text : string )
{
	var d : SCardDefinition;
	var i, j, n : int;
	var t, e, title : string;

	for( i = 0; i < 1000 && n < 12; i += 1 )
	{
		if( !NPGwent().GetGwentCardByIndex( i, d ) )
			continue;
		title = NPClean( GetLocStringByKeyExt( d.title ) );
		if( StrFindFirst( StrLower( NameToString( d.cardName ) + " " + title ), StrLower( text ) ) < 0 )
			continue;
		e = "";
		for( j = 0; j < d.effectFlags.Size(); j += 1 )
			e += " " + IntToString( (int)d.effectFlags[j] );
		t += "<br>" + IntToString( i ) + " " + NameToString( d.cardName ) + " '" + title + "' types " + IntToString( d.typeFlags ) + " fx" + e + " faction " + IntToString( (int)d.faction );
		n += 1;
	}
	NeuroProbe().Notify( "cards matching " + text + ":" + t );
}

// Dev: put card <n> (name) in the collection and the Northern Realms deck (index), or take it out again.
exec function neuro_test_gwent_card( n : name, index : int, add : bool )
{
	NeuroProbe().Notify( "test card " + NameToString( n ) + ": Geralt owns " + IntToString( NPGwent().GetPlayerCardCount( n ) ) + " before" );
	if( add )
	{
		NPGwent().AddCardToCollection( n );
		NPGwent().AddCardToDeck( GwintFaction_NothernKingdom, index );
	}
	else
	{
		NPGwent().RemoveCardFromDeck( GwintFaction_NothernKingdom, index );
		NPGwent().RemoveCardFromCollection( n );
	}
	NeuroProbe().Notify( "test card " + NameToString( n ) + " added " + NPBool( add ) + ", Geralt now owns " + IntToString( NPGwent().GetPlayerCardCount( n ) ) );
}

// Dev: in a match, draw the card with template <id> from Geralt's deck into his hand.
exec function neuro_test_gwent_draw( id : int )
{
	var cm : CScriptedFlashObject;
	var fn : CScriptedFlashFunction;

	cm = NPGwentCM();
	if( cm )
		fn = cm.GetMemberFlashFunction( "tryDrawSpecificCard" );
	if( fn )
		fn.InvokeSelfTwoArgs( FlashArgInt( 0 ), FlashArgInt( id ) );
	NeuroProbe().Notify( "test draw " + IntToString( id ) + ": function found " + NPBool( fn ) );
}

// Dev: how StrLen / StrMid count a non-ASCII character (built from the card title, no literal in the file).
exec function neuro_test_strlen()
{
	var d : SCardDefinition;
	var s : string;
	var i : int;

	for( i = 0; i < 1000; i += 1 )
	{
		if( NPGwent().GetGwentCardByIndex( i, d ) && StrFindFirst( GetLocStringByKeyExt( d.title ), "le de Tansarville" ) >= 0 )
			s = GetLocStringByKeyExt( d.title );
	}
	NeuroProbe().Notify( "strlen test: '" + s + "' StrLen " + IntToString( StrLen( s ) ) + ", StrMid(0,3) '" + StrMid( s, 0, 3 ) + "', StrMid(2,3) '" + StrMid( s, 2, 3 ) + "'" );
}

// Dev: tap hand slot <slot> the way a click would (to see what a card asks for next).
exec function neuro_test_gwent_tap( slot : int )
{
	var board, hand, c0 : CScriptedFlashObject;
	var tap : CScriptedFlashFunction;

	board = NPGwentBoard();
	if( board )
		hand = board.GetMemberFlashObject( "mcP1Hand" );
	if( hand )
	{
		hand.SetMemberFlashInt( "selectedCardIdx", slot );
		tap = hand.GetMemberFlashFunction( "handleTapOrLeftClick" );
	}
	if( tap )
		tap.InvokeSelf();
	c0 = NPGwentCtrl( 0 );
	NeuroProbe().Notify( "test tap " + IntToString( slot ) + ": tapped " + NPBool( tap ) + ", transaction card " + NPBool( c0 && c0.GetMemberFlashObject( "transactionCard" ) ) );
}

// Dev: give (add=true) or take back <qty> of item <n>, reporting the count before and after.
exec function neuro_test_give( n : name, qty : int, add : bool )
{
	var inv : CInventoryComponent;
	var before : int;

	inv = thePlayer.GetInventory();
	before = inv.GetItemQuantityByName( n );
	if( add )
		inv.AddAnItem( n, qty );
	else
		inv.RemoveItemByName( n, qty );
	NeuroProbe().Notify( "test give " + NameToString( n ) + ": " + IntToString( before ) + " -> " + IntToString( inv.GetItemQuantityByName( n ) ) );
}

// Test: move Geralt with the game's own move AI (vanilla MovePlayerFwd's recipe) to (x, y): does it
// route round walls? Real stick input interrupts it.
exec function neuro_test_aimove( x : float, y : float )
{
	var tree : CAIMoveToPoint;
	var deco : CAIPlayerActionDecorator;
	var dest, here : Vector;
	var z : float;
	var id : int;
	var actor : CActor;

	actor = thePlayer;
	here = thePlayer.GetWorldPosition();
	dest = here;
	dest.X = x;
	dest.Y = y;
	if( theGame.GetWorld().NavigationComputeZ( dest, dest.Z - 10.0, dest.Z + 10.0, z ) )
		dest.Z = z;
	tree = new CAIMoveToPoint in actor;
	tree.OnCreated();
	tree.enterExplorationOnStart = false;
	tree.params.moveSpeed = 1.0;
	tree.params.moveType = MT_Run;
	tree.params.destinationHeading = VecHeading( dest - here );
	tree.params.destinationPosition = dest;
	tree.params.maxIterationsNumber = 1;
	deco = new CAIPlayerActionDecorator in actor;
	deco.OnCreated();
	deco.interruptOnInput = true;
	deco.scriptedAction = tree;
	id = actor.ForceAIBehavior( deco, BTAP_Emergency );
	NeuroProbe().Notify( "aimove id=" + IntToString( id ) + " to " + FloatToStringPrec( dest.X, 1 ) + " " + FloatToStringPrec( dest.Y, 1 ) + " " + FloatToStringPrec( dest.Z, 1 ) );
}

// Round 43 check: Speech's format and filters. Expect 3 lines: "Barber says: Fancy a trim?",
// "[Dialogue] Chamberlain says: Get dressed.", "[Dialogue] Off with you." (the repeat and the unnamed line outside a conversation are dropped).
exec function neuro_test_speech()
{
	var probe : CNeuroProbe;

	probe = NeuroProbe();
	probe.speechRecent.Clear();
	probe.speechRecentAt.Clear();
	probe.Speech( "Barber", "<font color='#fff'>Fancy a trim?</font>", false );
	probe.Speech( "Barber", "Fancy a trim?", false );
	probe.Speech( "", "Nobody in particular.", false );
	probe.Speech( "Chamberlain", "Get dressed.", true );
	probe.Speech( "", "Off with you.", true );
}

// Round 45 check: the region, each active quest's region, and the leave warning for a stand-in objective.
exec function neuro_test_leaverisk( objective : string )
{
	var manager : CWitcherJournalManager;
	var entries : array< CJournalBase >;
	var q : CJournalQuest;
	var area : name;
	var i : int;
	var t : string;

	manager = theGame.GetJournalManager();
	theGame.GetCommonMapManager().GetCurrentJournalArea( area );
	t = "area=" + NameToString( area );
	manager.GetActivatedOfType( 'CJournalQuest', entries );
	for( i = 0; i < entries.Size(); i += 1 )
	{
		q = (CJournalQuest)entries[i];
		if( q && manager.GetEntryStatus( q ) == JS_Active )
			t += "<br>" + NeuroProbe().QuestTitle( q ) + " world=" + NameToString( q.GetWorld() );
	}
	t += "<br>risk for '" + objective + "': " + NeuroProbe().LeaveRisk( objective );
	NeuroProbe().Notify( t );
}

// Load the newest save whose file name contains part ("" = the newest): walk tests in another world.
exec function neuro_test_load( part : string )
{
	var saves : array< SSavegameInfo >;
	var i : int;

	theGame.ListSavedGames( saves );
	for( i = 0; i < saves.Size(); i += 1 )
	{
		if( StrFindFirst( saves[i].filename, part ) >= 0 )
		{
			NeuroProbe().Notify( "Loading " + saves[i].filename );
			theGame.LoadGameInit( saves[i], false );
			return;
		}
	}
	NeuroProbe().Notify( "No save called " + part );
}

// A real hit on whoever is played (Geralt or, after the vanilla exec Ciri(), her), through the game's damage system.
exec function neuro_test_hurt( points : float )
{
	var action : W3DamageAction;

	action = new W3DamageAction in theGame.damageMgr;
	action.Initialize( NULL, thePlayer, NULL, "neuro_test", EHRT_None, CPS_Undefined, false, false, false, true );
	action.AddDamage( theGame.params.DAMAGE_NAME_DIRECT, points );
	theGame.damageMgr.ProcessAction( action );
	delete action;
}

exec function neuro_test_replace()
{
	var ok : bool;

	ok = NPReplaceAll( "a; b;;c;", ";", "," ) == "a, b,,c," && NPReplaceAll( "Geralt hit Geralt", "Geralt", "Ciri" ) == "Ciri hit Ciri"
		&& NPReplaceAll( "", ";", "," ) == "" && NPReplaceAll( "none", ";", "," ) == "none" && NPReplaceAll( " x ", "y", "z" ) == " x ";
	NeuroProbe().Notify( "replace test ok: " + NPBool( ok ) + " [" + NPReplaceAll( "a; b;;c;", ";", "," ) + "]" );
}
