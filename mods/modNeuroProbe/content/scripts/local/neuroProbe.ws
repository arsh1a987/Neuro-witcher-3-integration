// =============================================================================
// Neuro Probe - first feasibility test for a Neuro-sama Witcher 3 integration.
// Tested target: The Witcher 3 Remastered 5.02 DX12 with TW3SE 1.4.4.
// Uses only new files + @wrapMethod/@addMethod, so no vanilla script is edited
// and no Script Merger is needed. TW3SE is required for TW3SE_Lua and AI routing.
//
// Every result is written to scriptslog.txt as one line:
//   NEURO|<engine seconds>|<event>|key=value;key=value
// Launch the game with  -net -debugscripts  for the log to be written.
// Drive the tests from the console (~) or with rw3d_cli exec "...".
// =============================================================================

// TW3SE (the Witcher 3 Script Extender, bin\x64_dx12\tw3se) runs Lua with the engine's own AI and
// physics queries, which plain WitcherScript can't reach.
import function TW3SE_Lua(code : string) : string;

function NeuroProbe() : CNeuroProbe
{
	return theGame.GetNeuroProbe();
}

function NPBool( b : bool ) : string
{
	if( b ) { return "true"; }
	return "false";
}

function NPF( f : float ) : string
{
	return FloatToStringPrec( f, 3 );
}

// TW3SE's world.walk checks floors, slopes, steps, water and clearance along a short direct leg.
// "yes", "no: <why>" (TW3SE's reason), or "unknown: <error>" when the query itself failed (e.g. a
// TW3SE version without it). Only ok decides: reached is the point the check got to, a Vector.
function NPTW3SEWalkCheck( startPos : Vector, endPos : Vector ) : string
{
	return TW3SE_Lua( "local a = {X = " + FloatToStringPrec( startPos.X, 2 ) + ", Y = " + FloatToStringPrec( startPos.Y, 2 ) + ", Z = " + FloatToStringPrec( startPos.Z, 2 ) + ", W = 1}; "
		+ "local b = {X = " + FloatToStringPrec( endPos.X, 2 ) + ", Y = " + FloatToStringPrec( endPos.Y, 2 ) + ", Z = " + FloatToStringPrec( endPos.Z, 2 ) + ", W = 1}; "
		+ "local ok, w = pcall(function() return w3.world.walk(a, b) end); "
		+ "if not ok then return 'unknown: ' .. tostring(w) end; "
		+ "if not w then return 'unknown: no answer' end; "
		+ "if w.ok then return 'yes' end; "
		+ "return 'no: ' .. tostring(w.why or 'no reason given')" );
}

// Strip characters that would break the one-line log format.
function NPClean( text : string ) : string
{
	var cleaned : string;

	cleaned = StrReplaceAll( text, "|", "/" );
	cleaned = StrReplaceAll( cleaned, ";", "," );
	return cleaned;
}

// Per gear kind: best item, best one Geralt can wear now, and what's worn (see RebuildBest).
struct NPGearBest
{
	var kind : string;
	var best : SItemUniqueId;
	var bestStat : float;
	var usable : SItemUniqueId;
	var usableStat : float;
	var hasUsable : bool;
	var wornStat : float;
	var hasWorn : bool;
}

statemachine class CNeuroProbe
{
	public var walkTarget	: Vector;
	public var walkLabel	: string;
	public var walkRange : float;	// > 0: plan a route with the navmesh pathfinder, stop within this range
	public var planOnly : bool;	// neuro_path_test: plan with every mode, report, don't walk
	// Steering: while steerActive, the player's locomotion controller (wrapped in the hooks)
	// moves Geralt in steerHeading at steerSpeed, exactly like stick input (1.0 = run, 0.6 = walk).
	public var steerActive : bool;
	// Diving: while diveActive, the CPlayer.IsCameraLockedToTarget wrapper sets the dive pitch
	// each frame (+1 up, -1 down), as the DiveUp/DiveDown buttons would.
	public var diveActive : bool;
	public var divePitchCmd : float;
	public var diveLoot : W3Container;	// container to dive to and loot
	public var diveMode : int;		// 1 loot diveLoot, 2 dive here, 3 surface
	public var planPartialOK : bool;	// long trips: a route to the reachable spot nearest the goal will do
	public var lastPlanPartial : bool;
	public var planExpanded : int;		// last PlanPath: cells searched and seconds taken (path_test)
	public var planSecs : float;
	public var planLog : string;		// last PlanPath: why it stopped where it did
	public var stuckSpots : array< Vector >;	// spots Geralt couldn't get through; plans avoid them for 10 min
	public var stuckTimes : array< float >;
	public var walkEntity : CEntity;	// set: the goal moves with this entity (NPCs walk around)
	public var lockedDoorPos : Vector;		// the locked door FindDoorToward saw last
	public var navAvoid : bool;			// Follow blends the engine's navmesh avoidance (neuro_nav_avoid)
	default navAvoid = true;
	public var routeSource : string;	// the route being walked: native (minimap), guide, planner, direct
	public var failReason : string;		// why the last walk failed: blocked, locked_door, no_route, timed_out, interrupted, interrupted_combat
	// a walk a fight interrupted, for neuro_resume_walk
	public var hasResume : bool;
	public var resumeTarget : Vector;
	public var resumeRange : float;
	public var resumeLabel : string;
	public var resumeEntity : CEntity;
	public var resumeTalk : CNewNPC;
	public var resumeLoot : W3Container;
	public var steerHeading : float;
	public var steerSpeed : float;
	public var steerCancelled : bool;	// player input or neuro_stop ended the walk
	public var placePos : array< Vector >;	// neuro_places IDs
	public var placeName : array< string >;
	public var lastChoiceCount : int;
	public var choiceTexts : array< string >;	// current dialogue options, as Neuro sees them
	public var timerWarned : bool;			// told Neuro about a timed choice already
	public var talkTarget : CNewNPC;		// start talking when the walk ends
	// Combat
	public var fightTarget : CActor;		// enemy the Fight state attacks (or the walk ends at)
	public var fightHeavy : bool;
	public var fightPauseUntil : float;	// signs/potions: the Fight loop holds its swings until then
	public var fightStance : int;		// neuro_stance: 0 aggressive (light/heavy as asked), 1 defensive, 2 signs
	public var stanceSign : bool;		// Neuro picked a sign with her stance: aggressive/defensive cast it too
	public var lastStaminaCue : float;
	public var lastWindNpc : CActor;	// the last enemy that started an attack on Geralt (any camera angle)
	public var lastWindAt : float;
	// While set, CR4Player.ProcessCombatActionHeading (wrapped) returns overrideHeading, so
	// attacks, signs and dodges go where Neuro said instead of where the camera looks.
	public var headingOverride : bool;
	public var overrideHeading : float;
	public var windupNpc : CActor;		// enemy whose wind-up slowed time
	public var windupSince : float;
	public var windupScale : float;		// slow-mo during visible wind-ups; 0 = default 0.15
	public var windupOff : bool;			// neuro_combat_slowmo(0)
	public var wasInCombat : bool;
	public var threatPending : bool;		// combat just started: time almost stopped until Neuro picks
	public var threatSince : float;
	public var threatFirst : CActor;		// who 'Fight' goes after
	public var lastCombatEnd : float;
	public var runStreak : int;			// fights in a row she ran from
	public var autoNextOff : bool;		// neuro_auto_next(false): stop after a kill
	// Who beat Geralt last time; kept across the reload so the nudge and neuro_bestiary() can use it.
	public var defeatNames : array< string >;
	public var defeatNoted : bool;
	public var defeatNudge : bool;
	// Menus: IDs from the last neuro_inventory / neuro_alchemy listing
	public var invItems : array< SItemUniqueId >;
	public var shopItems : array< SItemUniqueId >;	// s IDs from the last neuro_shop
	public var shopComp : CInventoryComponent;		// the shop that list came from
	public var talkName : string;			// talk by name: who to look for at the end of this walk
	public var lastDurCheck : float;		// worn-gear check, every 2 min out of combat
	public var lastSave, lastSaveHint : float;	// wall clock
	public var lastAutoSave : float;
	public var popupShown : bool;				// the message box on screen was announced
	public var popupTold : int;
	public var deathPos : Vector;				// deaths counted per place (any cause)
	public var deathAt : float;
	public var placeDeaths : int;
	public var hardHitters : array< CActor >;	// enemies that took 40%+ of Geralt's health in one blow
	public var objText : string;				// the tracked objective, and since when it hasn't changed
	public var objSince : float;
	public var lastStuckHint : float;
	public var boardTarget : W3NoticeBoard;	// open this board when the walk ends
	public var clueTarget : CGameplayEntity;	// examine this clue when the walk ends
	public var trailOn : bool;			// neuro_follow_trail: keep going clue to clue
	public var pendingSkill : ESkill;		// skill tree: show this skill's tab once it has opened
	public var hasPendingSkill : bool;
	public var pendingRecipe : name;		// alchemy: select this recipe once the menu has opened
	public var pendingRecipeAt : float;
	public var sensesUntil : float;		// witcher senses switch off again at this time
	public var bookPopup : BookPopupFeedback;	// the letter on screen for chat
	public var pageLines : array< string >;	// the last long list, for neuro_more
	public var pageAt : int;
	public var lastHitBy : string;			// 'Geralt hit by' throttle
	public var lastHitTime : float;
	public var passiveKind : string;		// the damage-over-time warning last given ("" = none going on)
	public var passiveWarnAt : float;
	public var lastLowHp : float;			// low-HP advice at most every 10 s
	public var lastPointsNudge : float;		// unspent skill points reminder every 10 min
	public var notifySeq : int;				// numbers every notification for the bridge
	public var outSeq : array< int >;		// notifications the bridge hasn't confirmed yet
	public var outText : array< string >;
	public var outKind : array< name >;
	public var pollPartSeq : int;			// the notification the last poll sent only part of		// per queued notification: '' or a kind a newer one replaces
	public var wasCiri : bool;
	public var climbOK : bool;				// a walk is pushing at a ledge on purpose: the game may climb it
	public var horseGallop : bool;			// riding: full speed instead of a gallop
	public var sneakOn : bool;				// slow walk, warnings about who faces Geralt
	public var lastSneak : float;
	public var lastSneakText : string;
	public var useTarget : CGameplayEntity;	// walking to an object to use it
	public var pressKey : string;			// for the bridge: a key to press once ("interact", "dismount")
	public var craftNames : array< name >;
	public var ciriReleaseAt : float;		// Ciri's special attack: when to let go of the button
	public var ciriReleaseAction : EBufferActionType;
	public var lastDurWarn : string;		// said once until it changes
	public var recipeNames : array< name >;
	public var lastLevel : int;
	public var lastTutorial : string;		// tutorial text already read out
	public var scouted : array< CGameplayEntity >;	// on-the-way finds already announced
	public var scoutedPins : array< Vector >;
	public var lastScout : float;
	// route style: 0 auto (road for long trips), 1 direct, 2 road, 3 explore (water is fine)
	public var travelStyle : int;			// neuro_travel_style
	public var nextStyle : int;			// one walk only: style + 1, 0 = none
	public var walkStyle : int;			// style of the walk in progress
	public var swimWarned : bool;			// deep-water warning said once per walk
	// travel and map
	public var ftTags : array< name >;		// signposts from the last neuro_signposts
	public var ftPos : array< Vector >;
	public var ftOk : array< bool >;		// discovered = can travel there
	public var ftPending : name;			// travel once the walk to a signpost ends
	public var wpPos : array< Vector >;		// waypoints from the last listing
	public var warnNpcs : array< CActor >;	// wind-up warnings: one per enemy per 3 s
	public var warnTimes : array< float >;
	public var gearBest : array< NPGearBest >;	// rebuilt per listing / sale / drop
	// death loops: same killer again and again
	public var defeatStreak : int;
	public var lastDefeatKey : string;
	public var lastDefeatTime : float;
	// menu watchdog
	public var lastActivity : float;		// last Notify = last time Neuro got feedback
	public var menuSince : float;
	public var menuWatchSecs : float;		// 0 = default 45 s
	public var menuWatchOff : bool;
	// stash
	public var stashTarget : W3Stash;
	public var stashItems : array< SItemUniqueId >;
	// quests
	public var questList : array< CJournalQuest >;
	public var lastReminder : float;
	public var lastQuestDist : float;
	// walks that keep failing
	public var lastFailGoal : Vector;
	public var lastFailPos : Vector;
	public var failRepeat : int;
	public var lastWalkFailed : bool;

	public var guardOn	: bool;
	public var slowOn	: bool;

	public function Init()
	{
		GotoState( 'NeuroProbe_Idle' );
		NPLog( "probe_ready", "timescale=" + NPF( theGame.GetTimeScale() ) );
	}

	// theGame (and this probe) survives death/load, but the player, NPCs and input
	// listeners don't, so reset everything each time the player spawns.
	public function OnPlayerSpawned()
	{
		known.Clear();
		hardHitters.Clear();
		popupShown = false;
		fightTarget = NULL;
		sweepOn = false;
		sweepDone.Clear();
		closeCallSaid = false;
		windupNpc = NULL;
		headingOverride = false;
		wasInCombat = false;
		threatPending = false;
		theGame.RemoveTimeScale( 'NeuroProbeThreat' );
		guardOn = false;
		slowOn = false;
		theGame.RemoveTimeScale( 'NeuroProbeSlowMo' );
		// a death mid-walk or mid-fight leaves the fake stick / dive held: let go of everything
		StopAll( false );
		// item and quest IDs from before a load can point at other things now
		invItems.Clear();
		shopItems.Clear();
		placePos.Clear();		// map pins of another world
		placeName.Clear();
		shopComp = NULL;
		stashItems.Clear();
		scouted.Clear();
		scoutedPins.Clear();
		stuckSpots.Clear();		// another world or another save: old spots mean nothing
		stuckTimes.Clear();
		recipeNames.Clear();
		questList.Clear();
		// peace mode used to be a fact, and facts go into save files: clear it from older saves
		if( FactsDoesExist( "neuro_test_peace" ) )
			FactsRemove( "neuro_test_peace" );
		RegisterKey( 'NeuroWalkNpc' );
		RegisterKey( 'NeuroWalkAhead' );
		RegisterKey( 'NeuroSign' );
		RegisterKey( 'NeuroGuard' );
		RegisterKey( 'NeuroSlowMo' );
		NPLog( "probe_reset", "timescale=" + NPF( theGame.GetTimeScale() ) );
		Notify( "Probe ready: Ins=list nearby, PgUp=walk ahead, PgDn=Igni, End=guard, Del=slow-mo" );
		ciriReleaseAt = 0;
		defeatNoted = false;
		if( defeatNudge )
		{
			defeatNudge = false;
			Notify( "Last time Geralt lost to " + DefeatList() + ". " + DefeatAdvice() );
		}
	}

	private function RegisterKey( action : name )
	{
		theInput.UnregisterListener( this, action );
		theInput.RegisterListener( this, 'OnNeuroKey', action );
	}

	// Walk keys toggle: pressing again while walking stops.
	event OnNeuroKey( action : SInputAction )
	{
		if( IsPressed( action ) )
		{
			// On-screen, because scriptslog.txt stays empty on 5.02.
			Notify( "Key " + NameToString( action.aName ) );

			if( action.aName == 'NeuroWalkNpc' )
				Notify( ListNearby( 40.0 ) );
			else if( action.aName == 'NeuroWalkAhead' && GetCurrentStateName() != 'NeuroProbe_Idle' )
				StopAll( true );
			else if( action.aName == 'NeuroWalkAhead' )
				StartLatentWalk( thePlayer.GetWorldPosition() + 15.0 * thePlayer.GetHeadingVector(), "ahead 15m" );
			else if( action.aName == 'NeuroSign' )
				CastSign( ST_Igni, "igni" );
			else if( action.aName == 'NeuroGuard' )
			{
				guardOn = !guardOn;
				SetGuard( guardOn );
				Notify( "Guard " + NPBool( guardOn ) );
			}
			else if( action.aName == 'NeuroSlowMo' )
			{
				slowOn = !slowOn;
				if( slowOn )
					SetSlowMo( 0.1 );
				else
					SetSlowMo( 1.0 );
				Notify( "Slow-mo " + NPBool( slowOn ) );
			}
		}
	}

	// Real seconds from the wall clock: keeps running while a menu pauses the game and isn't
	// slowed by slow-mo, unlike engine time. Whole seconds only, fine for watchdogs and caps.
	private var wallBase : int;

	public function WallNow() : float
	{
		// a float only counts in 128 s steps at ~1.8 billion, so count (in ints) from when the probe
		// started; it starts at 1 000 000 s so "never happened" fields at 0 still read as long ago,
		// and stays exact to the second for ~180 days of uptime, whatever the date
		if( wallBase == 0 )
			wallBase = theGame.GetUnixTimestamp() - 1000000;
		return (float)( theGame.GetUnixTimestamp() - wallBase );
	}

	public function Now() : float
	{
		return theGame.GetEngineTimeAsSeconds();
	}

	public function NPLog( evt : string, details : string )
	{
		LogChannel( 'NeuroProbe', "NEURO|" + NPF( Now() ) + "|" + evt + "|" + details );
	}

	public var recent : array< string >;	// last notifications, read back with neuro_last()

	// outKind runs alongside outSeq; after a script reload it may start out of step
	function SyncKinds()
	{
		if( outKind.Size() == outSeq.Size() )
			return;
		outKind.Clear();
		while( outKind.Size() < outSeq.Size() )
			outKind.PushBack( '' );
	}

	// verbatim: game text (subtitles, choices, books) that must not be reworded as Ciri.
	// kind: a notification a newer one of the same kind makes stale (a wind-up, the scouting list):
	// the older one still waiting for the bridge is dropped, so Neuro reads now, not a backlog.
	public function Notify( text : string, optional verbatim : bool, optional kind : name )
	{
		var i : int;

		if( !verbatim && IsCiri() )
			text = StrReplaceAll( text, "Geralt", "Ciri" );
		theGame.GetGuiManager().ShowNotification( "[NeuroProbe] " + text, 8000 );	// long enough to read off a screenshot
		SyncKinds();
		if( kind != '' )
		{
			for( i = outKind.Size() - 1; i >= 0; i -= 1 )
			{
				if( outKind[i] == kind )
				{
					outSeq.Erase( i );
					outText.Erase( i );
					outKind.Erase( i );
				}
			}
		}
		notifySeq += 1;		// always a fresh number: the bridge skips numbers it has seen and allows gaps
		NPLog( "notify", IntToString( notifySeq ) + "|" + NPClean( text ) );
		outSeq.PushBack( notifySeq );
		outText.PushBack( NPClean( text ) );
		outKind.PushBack( kind );
		if( outSeq.Size() > 200 )
		{
			outSeq.Erase( 0 );
			outText.Erase( 0 );
			outKind.Erase( 0 );
		}
		recent.PushBack( NPClean( text ) );
		lastActivity = WallNow();
		if( recent.Size() > 20 )
			recent.Erase( 0 );
	}

	// ---------------------------------------------------------------- queries

	public function FindHighlightedQuestPin( out pos : Vector, out label : string ) : bool
	{
		var mgr		: CCommonMapManager;
		var pins	: array< SCommonMapPinInstance >;
		var i, questPins : int;

		questPins = 0;
		mgr = theGame.GetCommonMapManager();
		pins = mgr.GetMapPinInstances( theGame.GetWorld().GetDepotPath() );

		for( i = 0; i < pins.Size(); i += 1 )
		{
			if( mgr.IsQuestPinType( pins[i].type ) )
			{
				questPins += 1;
				if( pins[i].isHighlighted )
				{
					pos = pins[i].position;
					label = NameToString( pins[i].type ) + "/" + NameToString( pins[i].tag );
					NPLog( "quest_pin", "found=true;label=" + label + ";questPins=" + IntToString( questPins ) + ";allPins=" + IntToString( pins.Size() ) );
					return true;
				}
			}
		}

		NPLog( "quest_pin", "found=false;questPins=" + IntToString( questPins ) + ";allPins=" + IntToString( pins.Size() ) );
		return false;
	}

	// Angle between where Geralt faces and the actor: ~0 = in front, ~180 = behind.
	public function AngleTo( actor : CActor ) : float
	{
		var toActor : Vector;
		toActor = actor.GetWorldPosition() - thePlayer.GetWorldPosition();
		return AbsF( AngleDistance( VecHeading( toActor ), thePlayer.GetHeading() ) );
	}

	// ------------------------------------------------------------- test 1: walk

	public function StartLatentWalk( target : Vector, label : string )
	{
		StopAll( false );
		walkTarget = target;
		walkRange = 0;
		walkLabel = label;
		GotoState( 'NeuroProbe_Walk' );
	}

	// ------------------------------------------------- nearby list (Skyrim-style)
	// Neuro gets a list with stable IDs and tags, then picks one: walk_to(id).
	// IDs stay the same for an actor until the player respawns.

	public var known : array< CGameplayEntity >;	// actors and containers share one ID space
	public var lootTarget : W3Container;	// set while walking over to loot
	// loot sweep: every container free to take within sweepRadius of where it started
	public var sweepOn : bool;
	public var sweepDispatch : bool;		// the sweep's own Loot() call: its StopAll doesn't end the sweep
	public var sweepOrigin : Vector;
	public var sweepRadius : float;
	public var sweepAt : float;
	public var sweepDone : array< CGameplayEntity >;
	public var sweepBoxes : int;
	public var sweepBodies : int;
	public var sweepHerbs : int;
	public var sweepCrowns : int;
	public var sweepBulk : int;
	public var sweepNotable : string;
	public var closeCallSaid : bool;		// "close call" said once per fight
	public var gwentCards : array< name >;	// Gwent card IDs (g0, g1...) for neuro_gwent_*
	public var gwentHand, gwentMine : array< int >;	// match IDs: h = hand, b = Geralt's board (Flash instanceIds)
	public var gwentPendHolder, gwentPendText : string;	// a card picked up, waiting to be put down
	public var gwentPendTarget, gwentPendTries : int;

	public function IdOf( a : CGameplayEntity ) : int
	{
		var i : int;

		i = known.FindFirst( a );
		if( i >= 0 )
			return i;
		// long sessions: reuse a slot whose entity is gone, so IDs of live ones stay put
		if( known.Size() >= 300 )
		{
			for( i = 0; i < known.Size(); i += 1 )
			{
				if( !known[i] )
				{
					known[i] = a;
					return i;
				}
			}
		}
		known.PushBack( a );
		return known.Size() - 1;
	}

	// Map pins carry the tag of the entity they point at, which tells us roles
	// (Shopkeeper, Blacksmith, ...) and quest markers. Unverified in game yet.
	public function PinTags( a : CActor, pins : array< SCommonMapPinInstance >, mgr : CCommonMapManager, out score : int ) : string
	{
		var i : int;
		var s : string;

		for( i = 0; i < pins.Size(); i += 1 )
		{
			if( pins[i].isDisabled || !IsNameValid( pins[i].tag ) || !a.HasTag( pins[i].tag ) )
				continue;
			if( pins[i].isHighlighted )
			{
				s += " [Tracked quest target]";
				score += 100;
			}
			else if( mgr.IsQuestPinType( pins[i].type ) )
			{
				s += " [Quest]";
				score += 50;
			}
		}
		return s;
	}

	public function DescribeActor( a : CActor, pins : array< SCommonMapPinInstance >, mgr : CCommonMapManager, out score : int ) : string
	{
		var s, n : string;
		var d : float;
		var npc : CNewNPC;
		var merchant : W3MerchantComponent;

		score = 0;
		d = VecDistance( thePlayer.GetWorldPosition(), a.GetWorldPosition() );
		n = a.GetDisplayName();
		if( n == "" )
			n = "Unnamed";
		s = IntToString( IdOf( a ) ) + ": " + NPClean( n ) + " " + FloatToStringPrec( d, 0 ) + "m";

		if( a.IsAlive() && a.GetAttitude( thePlayer ) == AIA_Hostile )
		{
			s += " [Hostile]";
			score += 30;
		}
		if( a.IsMonster() )
			s += " [Monster" + MonsterKind( a ) + "]";
		else if( a.IsAnimal() )
			s += " [Animal]";

		npc = (CNewNPC)a;
		if( npc && npc.IsHorse() )
			s += " [Horse]";
		if( npc && a.IsAlive() )
		{
			if( npc.GetNPCType() == ENGT_Quest )
			{
				s += " [Quest NPC]";
				score += 40;
			}
			else if( npc.GetNPCType() == ENGT_Guard )
				s += " [Guard]";

			// level only matters for judging a fight
			if( a.GetAttitude( thePlayer ) == AIA_Hostile || a.IsMonster() )
				s += " [Lvl " + IntToString( npc.GetLevel() ) + "]";
			if( a.IsInCombat() )
				s += " [In combat]";
			if( npc.CanStartTalk() )
			{
				s += " [Can talk]";
				score += 5;
			}
			else if( npc.IsAtWork() )
				s += " [Working]";
		}

		// Role pins don't carry the NPC's tag (the tavern merchant got none); the shop
		// menu reads the role from this component instead. Craftsmen use a subclass.
		merchant = (W3MerchantComponent)a.GetComponentByClassName( 'W3MerchantComponent' );
		if( merchant )
		{
			if( RoleLabel( merchant.GetMapPinType() ) != "" )
				s += " [" + RoleLabel( merchant.GetMapPinType() ) + "]";
			else
				s += " [" + NameToString( merchant.GetMapPinType() ) + "]";
			score += 20;
		}
		s += PinTags( a, pins, mgr, score );
		return s;
	}

	// e.g. ": Necrophage". Empty when the game has no category for the actor.
	public function MonsterKind( a : CActor ) : string
	{
		var cat : EMonsterCategory;
		var snd : CName;
		var b1, b2, b3 : bool;

		theGame.GetMonsterParamsForActor( a, cat, snd, b1, b2, b3 );
		switch( cat )
		{
			case MC_Relic:		return ": Relict";
			case MC_Necrophage:	return ": Necrophage";
			case MC_Cursed:		return ": Cursed";
			case MC_Beast:		return ": Beast";
			case MC_Insectoid:	return ": Insectoid";
			case MC_Vampire:	return ": Vampire";
			case MC_Specter:	return ": Specter";
			case MC_Draconide:	return ": Draconid";
			case MC_Hybrid:		return ": Hybrid";
			case MC_Troll:		return ": Ogroid";
			case MC_Magicals:	return ": Elementa";
		}
		return "";
	}

	// Most important first: tracked target, quest, hostile, roles, talkable; then by distance.
	// NPCs she can't talk to, fight, trade with or follow are left out.
	public function ListNearby( range : float ) : string
	{
		var actors	: array< CActor >;
		var lines	: array< string >;
		var scores	: array< float >;
		var pins	: array< SCommonMapPinInstance >;
		var mgr		: CCommonMapManager;
		var i, j, score : int;
		var line, text : string;
		var key, tmpF : float;
		var tmpS : string;

		mgr = theGame.GetCommonMapManager();
		pins = mgr.GetMapPinInstances( theGame.GetWorld().GetDepotPath() );
		actors = GetActorsInRange( thePlayer, range, 60, '', true );

		for( i = 0; i < actors.Size(); i += 1 )
		{
			if( actors[i] == thePlayer )
				continue;
			line = DescribeActor( actors[i], pins, mgr, score );
			// Big cities have dozens of ambient NPCs: keep only ones she can talk to, fight,
			// trade with, follow for a quest or ride.
			if( StrFindFirst( line, "[Can talk]" ) < 0 && StrFindFirst( line, "[Hostile]" ) < 0 && score <= 5
				&& !( (CNewNPC)actors[i] && ((CNewNPC)actors[i]).IsHorse() ) )
				continue;
			// sort key: importance first, distance breaks ties
			key = score * 1000.0 - VecDistance( thePlayer.GetWorldPosition(), actors[i].GetWorldPosition() );
			lines.PushBack( line );
			scores.PushBack( key );
		}

		return SortedText( lines, scores, "Nobody nearby", "nearby" );
	}

	// Highest key first, at most 8 lines on screen.
	public function SortedText( lines : array< string >, scores : array< float >, empty : string, evt : string ) : string
	{
		var i, j : int;
		var tmpF : float;
		var tmpS, text : string;

		for( i = 0; i < lines.Size(); i += 1 )
		{
			for( j = i + 1; j < lines.Size(); j += 1 )
			{
				if( scores[j] > scores[i] )
				{
					tmpF = scores[i];	scores[i] = scores[j];	scores[j] = tmpF;
					tmpS = lines[i];	lines[i] = lines[j];	lines[j] = tmpS;
				}
			}
		}
		pageLines.Clear();
		for( i = 0; i < lines.Size(); i += 1 )
		{
			NPLog( evt, lines[i] );
			pageLines.PushBack( lines[i] );
			if( i < 8 )
				text += lines[i] + "<br>";
		}
		pageAt = 8;
		if( lines.Size() == 0 )
			text = empty;
		else if( lines.Size() > 8 )
			text += "(+" + IntToString( lines.Size() - 8 ) + " more: neuro_more())";
		return text;
	}

	// ------------------------------------------------------------ containers / loot

	// Same rule the loot popup uses before it fires the 'StealingAction' reaction.
	public function IsStealable( c : W3Container ) : bool
	{
		return !( c.disableStealing || c.HasQuestItem() || (W3Herb)c || (W3ActorRemains)c );
	}

	public function ContainerName( c : W3Container ) : string
	{
		var remains : W3ActorRemains;
		var n : string;

		remains = (W3ActorRemains)c;
		if( remains && remains.GetOwner() )
			return "Body of " + NPClean( remains.GetOwner().GetDisplayName() );
		n = c.GetDisplayName();
		if( n == "" )
			n = "Container";
		return NPClean( n );
	}

	// Items the loot popup would show (same filter as W3Container.TakeAllItems).
	public function VisibleItems( c : W3Container ) : array< SItemUniqueId >
	{
		var all, shown : array< SItemUniqueId >;
		var inv : CInventoryComponent;
		var i : int;

		inv = c.GetInventory();
		if( inv )
		{
			inv.GetAllItems( all );
			for( i = 0; i < all.Size(); i += 1 )
			{
				if( inv.ItemHasTag( all[i], 'Lootable' ) || ( !inv.ItemHasTag( all[i], 'NoDrop' ) && !inv.ItemHasTag( all[i], theGame.params.TAG_DONT_SHOW ) ) )
					shown.PushBack( all[i] );
			}
		}
		return shown;
	}

	public function ListContainers( range : float ) : string
	{
		var ents	: array< CGameplayEntity >;
		var lines	: array< string >;
		var scores	: array< float >;
		var c		: W3Container;
		var items	: array< SItemUniqueId >;
		var i, n, score : int;
		var d : float;
		var line : string;

		FindGameplayEntitiesInRange( ents, thePlayer, range, 60, '', 0, NULL, 'W3Container' );
		for( i = 0; i < ents.Size(); i += 1 )
		{
			c = (W3Container)ents[i];
			if( !c || c.disableLooting || c.IsEmpty() )
				continue;
			items = VisibleItems( c );
			n = items.Size();
			if( n == 0 )
				continue;
			d = VecDistance( thePlayer.GetWorldPosition(), c.GetWorldPosition() );
			score = 0;
			line = IntToString( IdOf( c ) ) + ": " + ContainerName( c ) + " " + FloatToStringPrec( d, 0 ) + "m, " + IntToString( n ) + " items";
			if( c.HasQuestItem() )
			{
				line += " [Quest item]";
				score += 50;
			}
			if( (W3Herb)c )
				line += " [Herb]";
			if( c.IsLocked() )
				line += " [Locked]";
			if( IsStealable( c ) )
				line += " [Steal]";
			if( UnderwaterDepth( c.GetWorldPosition() ) > 0 )
				line += " [Underwater, " + FloatToStringPrec( UnderwaterDepth( c.GetWorldPosition() ), 0 ) + "m deep]";
			lines.PushBack( line );
			scores.PushBack( score * 1000.0 - d );
		}
		return SortedText( lines, scores, "No lootable containers nearby", "container" );
	}

	// Metres of water above p (0 when p isn't under water).
	public function UnderwaterDepth( p : Vector ) : float
	{
		var world : CWorld;
		var wl, z : float;
		var dry : bool;

		world = theGame.GetWorld();
		wl = world.GetWaterLevel( p );
		if( world.GetWaterDepth( p, true ) <= 0.5 || wl <= p.Z + 0.5 )
			return 0;
		// a cave or cellar under a river has the water's surface above it too (container 11 sat
		// 21 m below one); walkable floor at its own height means it's dry: river and lake beds
		// aren't walkable once the water is deeper than Geralt can wade
		if( wl - p.Z > 2.0 )
		{
			dry = world.NavigationComputeZ( p, p.Z - 1.5, p.Z + 1.5, z );
			if( dry )
				return 0;
		}
		return wl - p.Z;
	}

	public function IsDeepWater( p : Vector ) : bool
	{
		return theGame.GetWorld().GetWaterDepth( p, true ) > 1.0;
	}

	public function ContainerById( id : int ) : W3Container
	{
		if( id < 0 || id >= known.Size() )
			return NULL;
		return (W3Container)known[id];
	}

	// Walks over, then opens the game's own loot window so chat sees the items;
	// Neuro then picks with take_all / take(n) / close (they press the window's buttons).
	public function Loot( id : int )
	{
		var c : W3Container;
		var spot : Vector;

		c = ContainerById( id );
		if( id >= 0 && id < known.Size() && !known[id] )
			Notify( "loot: " + IntToString( id ) + " is gone (emptied or despawned)" );
		else if( !c )
			Notify( "loot: " + IntToString( id ) + " is not a container, list containers first" );
		else if( c.IsLocked() )
			Notify( "loot: " + ContainerName( c ) + " is locked" );
		else if( VecDistance2D( thePlayer.GetWorldPosition(), c.GetWorldPosition() ) <= 2.5 )
		{
			StopAll( false );
			lootTarget = c;
			GotoState( 'NeuroProbe_Loot' );
		}
		else if( UnderwaterDepth( c.GetWorldPosition() ) > 1.5 )
		{
			// swim to the surface right above it; the loot state dives from there
			spot = c.GetWorldPosition();
			spot.Z = theGame.GetWorld().GetWaterLevel( spot );
			StartPathWalk( spot, 1.5, ContainerName( c ) );
			walkStyle = 3;
			lootTarget = c;
		}
		else
		{
			StartPathWalk( c.GetWorldPosition(), 1.6, ContainerName( c ) );
			lootTarget = c;
		}
	}

	// neuro_loot_sweep: every container free to take within r m of here (12 by default, 15 at most),
	// nearest first, through the same loot window as loot(id). Locked, underwater and [Steal]
	// containers are skipped: stealing stays her call. CombatTick moves on to the next one.
	public function StartSweep( r : float )
	{
		if( thePlayer.IsInCombat() )
		{
			Notify( "Loot sweep: not while a fight is on. Deal with the enemies first" );
			return;
		}
		StopAll( false );
		sweepRadius = r;
		if( sweepRadius <= 0 )
			sweepRadius = 12.0;
		if( sweepRadius > 15.0 )
			sweepRadius = 15.0;
		sweepOrigin = thePlayer.GetWorldPosition();
		sweepDone.Clear();
		sweepBoxes = 0;
		sweepBodies = 0;
		sweepHerbs = 0;
		sweepCrowns = 0;
		sweepBulk = 0;
		sweepNotable = "";
		sweepOn = true;
		if( !IsCiri() )
			RebuildBest();		// Geralt's gear for the comparisons (Ciri has none of his)
		SweepNext();
	}

	public function SweepNext()
	{
		var ents : array< CGameplayEntity >;
		var items : array< SItemUniqueId >;
		var c, best : W3Container;
		var w : W3PlayerWitcher;
		var i : int;
		var d, bestD : float;
		var horse : bool;

		w = GetWitcherPlayer();
		if( w && w.GetEncumbrance() > w.GetMaxRunEncumbrance( horse ) )
		{
			EndSweep( "Geralt is overloaded" );
			return;
		}
		// measured from where the sweep started, so it can't creep across a village
		FindGameplayEntitiesInRange( ents, thePlayer, sweepRadius + VecDistance( thePlayer.GetWorldPosition(), sweepOrigin ), 80, '', 0, NULL, 'W3Container' );
		bestD = 100000.0;
		for( i = 0; i < ents.Size(); i += 1 )
		{
			c = (W3Container)ents[i];
			if( !c || sweepDone.Contains( ents[i] ) || c.disableLooting || c.IsEmpty() || c.IsLocked() || IsStealable( c ) )
				continue;
			if( VecDistance( sweepOrigin, c.GetWorldPosition() ) > sweepRadius || UnderwaterDepth( c.GetWorldPosition() ) > 0 )
				continue;
			items = VisibleItems( c );
			if( items.Size() == 0 )
				continue;
			d = VecDistance( thePlayer.GetWorldPosition(), c.GetWorldPosition() );
			if( d < bestD )
			{
				bestD = d;
				best = c;
			}
		}
		if( !best )
		{
			EndSweep( "" );
			return;
		}
		sweepDone.PushBack( (CGameplayEntity)best );
		sweepAt = Now();
		sweepDispatch = true;
		Loot( IdOf( best ) );
		sweepDispatch = false;
	}

	// Before taking: what's in it, for the summary at the end.
	public function SweepTally( c : W3Container )
	{
		var inv : CInventoryComponent;
		var items : array< SItemUniqueId >;
		var i, q : int;
		var nm : string;

		if( (W3ActorRemains)c )
			sweepBodies += 1;
		else if( (W3Herb)c )
			sweepHerbs += 1;
		else
			sweepBoxes += 1;
		inv = c.GetInventory();
		items = VisibleItems( c );
		for( i = 0; i < items.Size(); i += 1 )
		{
			q = inv.GetItemQuantity( items[i] );
			if( inv.GetItemName( items[i] ) == 'Crowns' )
			{
				sweepCrowns += q;
				continue;
			}
			nm = NPClean( GetLocStringByKeyExt( inv.GetItemLocalizedNameByUniqueID( items[i] ) ) );
			if( GearKindIn( inv, items[i] ) != "" && !IsCiri() )
				sweepNotable += ", " + nm + GearCompare( inv, items[i] );
			else if( GearKindIn( inv, items[i] ) != "" )
				sweepNotable += ", " + nm;
			else if( inv.IsRecipeOrSchematic( items[i] ) || inv.IsItemReadable( items[i] ) || inv.IsItemQuest( items[i] ) )
				sweepNotable += ", " + nm;
			else
				sweepBulk += q;
		}
	}

	public function NumWord( n : int, one : string, many : string ) : string
	{
		if( n == 1 )
			return "1 " + one;
		return IntToString( n ) + " " + many;
	}

	// why "" = finished; otherwise what stopped it. One summary either way.
	public function EndSweep( why : string )
	{
		var head, counts, loot : string;

		if( !sweepOn )
			return;
		sweepOn = false;
		sweepDone.Clear();
		if( why == "" )
			head = "Loot sweep done";
		else
			head = "Loot sweep stopped (" + why + ")";
		if( sweepBodies > 0 )
			counts += ", " + NumWord( sweepBodies, "body", "bodies" );
		if( sweepBoxes > 0 )
			counts += ", " + NumWord( sweepBoxes, "container", "containers" );
		if( sweepHerbs > 0 )
			counts += ", " + NumWord( sweepHerbs, "herb", "herbs" );
		if( counts == "" )
		{
			Notify( head + ": nothing free to take within " + FloatToStringPrec( sweepRadius, 0 ) + " m (locked and [Steal] containers are left for you)" );
			return;
		}
		loot = sweepNotable;
		if( sweepCrowns > 0 )
			loot += ", +" + IntToString( sweepCrowns ) + " crowns";
		if( sweepBulk > 0 )
			loot += ", +" + IntToString( sweepBulk ) + " other items";
		if( loot == "" )
			loot = ", nothing";
		Notify( head + " (" + StrAfterFirst( counts, ", " ) + "): " + StrAfterFirst( loot, ", " ) + "." + BetterGearText() + WeightWarning() );
	}

	// neuro_dive / neuro_surface
	public function StartDive( mode : int )
	{
		StopAll( false );
		diveLoot = NULL;
		diveMode = mode;
		GotoState( 'NeuroProbe_Dive' );
	}

	public function GetLootPopup() : CR4LootPopup
	{
		return (CR4LootPopup)theGame.GetGuiManager().GetPopup( 'LootPopup' );
	}

	// n = -1 takes everything. Goes through the open window, so the game's own theft
	// and looting reactions, sounds and window refresh all happen as for a player.
	public function TakeFromWindow( n : int )
	{
		var popup : CR4LootPopup;
		var label : string;

		popup = GetLootPopup();
		if( !popup || popup.NeuroCount() == 0 )
		{
			Notify( "take: no loot window open, use loot(id) first" );
		}
		else if( n < 0 )
		{
			popup.OnPopupTakeAllItems();
			Notify( "Took everything" + BetterGearText() + WeightWarning() );
		}
		else if( n >= popup.NeuroCount() )
		{
			Notify( "take: no item " + IntToString( n ) + ", the window has " + IntToString( popup.NeuroCount() ) );
		}
		else
		{
			label = popup.NeuroLabel( n );
			popup.OnPopupTakeItem( n );
			popup = GetLootPopup();
			if( popup && popup.NeuroCount() > 0 )
				Notify( "Took " + label + BetterGearText() + WeightWarning() + ". Left (numbers changed):<br>" + popup.NeuroItems() );
			else
				Notify( "Took " + label + ", container now empty" + BetterGearText() + WeightWarning() );
		}
	}

	public function CloseLootWindow()
	{
		var popup : CR4LootPopup;

		popup = GetLootPopup();
		if( !popup )
		{
			Notify( "No loot window is open" );
			return;
		}
		popup.OnCloseLootWindow();
		Notify( "Loot window closed" );
	}

	// ------------------------------------------------------------------ doors

	// Closed doors cut the navmesh, so walks through them fail or get stuck. Pick the
	// closed door that makes the smallest detour toward the goal. Locked ones are skipped
	// (reported through foundLocked) since Geralt can't open them either.
	public var foundLocked : bool;

	public function FindDoorToward( goal : Vector ) : CDoorComponent
	{
		var ents : array< CGameplayEntity >;
		var d, best : CDoorComponent;
		var i : int;
		var me, p : Vector;
		var cost, bestCost, direct : float;

		foundLocked = false;
		me = thePlayer.GetWorldPosition();
		direct = VecDistance( me, goal );
		bestCost = direct + 12.0;
		FindGameplayEntitiesInRange( ents, thePlayer, 20.0, 60 );
		for( i = 0; i < ents.Size(); i += 1 )
		{
			d = (CDoorComponent)ents[i].GetComponentByClassName( 'CDoorComponent' );
			// The tavern's back door reports IsInteractive()=false yet sits on the only route,
			// so any closed, unlocked door counts.
			if( !d || d.IsOpen() )
				continue;
			p = ents[i].GetWorldPosition();
			cost = VecDistance( me, p ) + VecDistance( p, goal );
			if( cost >= bestCost )
				continue;
			if( d.IsLocked() )
			{
				foundLocked = true;
				lockedDoorPos = p;
				continue;
			}
			best = d;
			bestCost = cost;
		}
		return best;
	}

	public function WalkToId( id : int )
	{
		var a : CGameplayEntity;
		var d : float;

		if( id < 0 || id >= known.Size() || !known[id] )
		{
			Notify( "walk_to: unknown id " + IntToString( id ) + ", list nearby first" );
		}
		else
		{
			a = known[id];
			d = VecDistance( thePlayer.GetWorldPosition(), a.GetWorldPosition() );
			if( d > 300.0 )
			{
				Notify( "walk_to: " + NPClean( a.GetDisplayName() ) + " is " + FloatToStringPrec( d, 0 ) + " m away, too far" );
			}
			else
			{
				// The Merchant walked off while Geralt ran to him: follow the NPC's live position.
				StartPathWalk( a.GetWorldPosition(), 3.0, NPClean( a.GetDisplayName() ) );
				walkEntity = a;
			}
		}
	}

	// ------------------------------------------------------------ places (exploration)

	// Map pins the player knows about (signposts, "?" spots, nests, notice boards, entrances,
	// quest markers), nearest first. "Undiscovered" = on the map but not visited yet.
	public function ListPlaces( range : float ) : string
	{
		var mgr : CCommonMapManager;
		var pins : array< SCommonMapPinInstance >;
		var lines : array< string >;
		var scores : array< float >;
		var me : Vector;
		var i, id : int;
		var d, dx, dy : float;
		var line, nm, dir : string;

		mgr = theGame.GetCommonMapManager();
		pins = mgr.GetMapPinInstances( theGame.GetWorld().GetDepotPath() );
		me = thePlayer.GetWorldPosition();
		for( i = 0; i < pins.Size(); i += 1 )
		{
			if( pins[i].isDisabled || !pins[i].isKnown )
				continue;
			d = VecDistance2D( me, pins[i].position );
			if( d > range || d < 3.0 )
				continue;
			nm = PlaceLabel( pins[i].type );
			if( pins[i].customNameId > 0 )
				nm = GetLocStringById( pins[i].customNameId ) + " (" + nm + ")";
			dx = pins[i].position.X - me.X;
			dy = pins[i].position.Y - me.Y;
			dir = "";
			if( dy > 0.4 * AbsF( dx ) )
				dir = "N";
			else if( dy < -0.4 * AbsF( dx ) )
				dir = "S";
			if( dx > 0.4 * AbsF( dy ) )
				dir += "E";
			else if( dx < -0.4 * AbsF( dy ) )
				dir += "W";
			id = PlaceId( pins[i].position, NPClean( nm ) );
			line = "p" + IntToString( id ) + ": " + NPClean( nm ) + " " + FloatToStringPrec( d, 0 ) + "m " + dir;
			if( !pins[i].isDiscovered )
				line += " [Undiscovered]";
			if( pins[i].isHighlighted )
				line += " [Tracked]";
			lines.PushBack( line );
			scores.PushBack( -d );
		}
		return SortedText( lines, scores, "No known places within " + FloatToStringPrec( range, 0 ) + " m", "place" );
	}

	// Map pin types are internal names; say what they are.
	public function PlaceLabel( t : name ) : string
	{
		switch( t )
		{
			case 'NotDiscoveredPOI':	return "Unexplored place (?)";
			case 'RoadSign':			return "Signpost";
			case 'NoticeBoard':			return "Notice board";
			case 'MonsterNest':			return "Monster nest";
			case 'BossAndTreasure':		return "Guarded treasure";
			case 'TreasureHuntMappin':	return "Treasure hunt";
			case 'BanditCampfire':		return "Bandit camp";
			case 'BanditCamp':			return "Bandit camp";
			case 'PlaceOfPower':		return "Place of power";
			case 'Contraband':			return "Smugglers' cache";
			case 'RescuingTown':		return "Village in trouble";
			case 'SpoilsOfWar':			return "Abandoned site";
			case 'InfestedVineyard':	return "Infested vineyard";
			case 'Hideout':				return "Hideout";
			case 'Entrance':			return "Entrance";
			case 'Harbor':				return "Harbor";
		}
		return NameToString( t );
	}

	public function GoPlace( id : int )
	{
		if( id < 0 || id >= placePos.Size() )
			Notify( "go: unknown place p" + IntToString( id ) + ", list places first" );
		else
			StartPathWalk( placePos[id], 5.0, placeName[id] );	// pins often sit inside props (treasure camp ended 5.5 m off)
	}

	// Nearest place that is on the map but not visited yet.
	// The nearest map place not visited yet (a "?" or a place of interest), within 600 m.
	public function NearestUndiscovered( out pos : Vector, out label : string ) : bool
	{
		var mgr : CCommonMapManager;
		var pins : array< SCommonMapPinInstance >;
		var me : Vector;
		var i, best : int;
		var d, bestD : float;

		mgr = theGame.GetCommonMapManager();
		pins = mgr.GetMapPinInstances( theGame.GetWorld().GetDepotPath() );
		me = thePlayer.GetWorldPosition();
		best = -1;
		bestD = 600.0;
		for( i = 0; i < pins.Size(); i += 1 )
		{
			if( pins[i].isDisabled || !pins[i].isKnown || pins[i].isDiscovered )
				continue;
			d = VecDistance2D( me, pins[i].position );
			if( d > 3.0 && d < bestD )
			{
				bestD = d;
				best = i;
			}
		}
		if( best < 0 )
			return false;
		pos = pins[best].position;
		label = PlaceLabel( pins[best].type );
		return true;
	}

	public function Explore()
	{
		var pos : Vector;
		var label : string;

		if( !NearestUndiscovered( pos, label ) )
			Notify( "explore: nothing undiscovered within 600 m" );
		else
			StartPathWalk( pos, 5.0, "undiscovered " + label );
	}

	// Side things worth a detour, for the reminders: Neuro shouldn't only be pushed down the main story.
	public function SideHint() : string
	{
		var pos : Vector;
		var label, text : string;
		var board : W3NoticeBoard;

		if( NearestUndiscovered( pos, label ) )
			text = " On the side: an undiscovered " + label + " " + FloatToStringPrec( VecDistance2D( thePlayer.GetWorldPosition(), pos ), 0 ) + " m " + Compass( pos ) + " (neuro_explore())";
		board = NearestBoard( 300.0 );
		if( board )
		{
			if( text == "" )
				text = " On the side:";
			else
				text += ",";
			text += " a notice board " + FloatToStringPrec( VecDistance2D( thePlayer.GetWorldPosition(), board.GetWorldPosition() ), 0 ) + " m " + Compass( board.GetWorldPosition() ) + " with contracts and odd jobs (neuro_board())";
		}
		return text;
	}

	// neuro_path_test: plan to an actor/container ID with every planner mode, no walking.
	public function PathTest( id : int )
	{
		if( id < 0 || id >= known.Size() || !known[id] )
			Notify( "path_test: unknown id " + IntToString( id ) );
		else
		{
			StopAll( false );
			walkTarget = known[id].GetWorldPosition();
			walkRange = 2.0;
			walkLabel = NPClean( known[id].GetDisplayName() );
			planOnly = true;
			GotoState( 'NeuroProbe_Walk' );
		}
	}

	// Walk to goal along a route planned on the navmesh (PlanPath), stopping within range.
	// The nearest spot Geralt can stand on: the goal itself when it's on the navmesh.
	public function SnapToWalkable( p : Vector ) : Vector
	{
		var world : CWorld;
		var q, spot : Vector;
		var z : float;
		var onMesh, clear, found : bool;

		world = theGame.GetWorld();
		q = p;
		onMesh = world.NavigationComputeZ( q, q.Z - 4.0, q.Z + 4.0, z );
		if( onMesh )
		{
			q.Z = z;
			clear = world.NavigationCircleTest( q, 0.4, true );
			if( clear )
				return q;
		}
		found = world.NavigationFindSafeSpot( q, 0.5, 15.0, spot );
		if( found )
			return spot;
		return p;
	}

	public function StyleOf( rs : name ) : int
	{
		if( rs == 'direct' )		return 1;
		if( rs == 'road' )		return 2;
		if( rs == 'explore' )	return 3;
		if( rs != '' && rs != 'auto' )
			Notify( "Unknown route style " + NameToString( rs ) + ": using auto (styles: auto, direct, road, explore)" );
		return 0;
	}

	public function StyleText( n : int ) : string
	{
		if( n == 1 )	return "direct (shortest way, around obstacles, avoids water)";
		if( n == 2 )	return "road (follows roads toward the target)";
		if( n == 3 )	return "explore (straight across, swimming is fine)";
		return "auto (the game's own routes, in hops on long trips)";
	}

	public function StartPathWalk( goal : Vector, range : float, label : string )
	{
		StopAll( false );
		walkStyle = travelStyle;
		if( nextStyle > 0 )
			walkStyle = nextStyle - 1;
		nextStyle = 0;
		walkEntity = NULL;
		walkTarget = goal;
		walkRange = range;
		walkLabel = label;
		GotoState( 'NeuroProbe_Walk' );
	}

	public function StopAll( notify : bool )
	{
		// any other command ends a sweep (the sweep's own walks and loot windows don't)
		if( sweepOn && !sweepDispatch )
			EndSweep( "another command" );
		talkTarget = NULL;
		talkName = "";
		stashTarget = NULL;
		boardTarget = NULL;
		clueTarget = NULL;
		useTarget = NULL;
		trailOn = false;
		ftPending = '';
		if( sensesUntil > 0 )
			SensesOff();
		fightTarget = NULL;
		headingOverride = false;
		if( steerActive )
			steerCancelled = true;
		steerActive = false;
		steerSpeed = 0;
		thePlayer.SetSprintToggle( false );
		diveActive = false;
		divePitchCmd = 0;
		lootTarget = NULL;
		thePlayer.ActionCancelAll();
		if( GetCurrentStateName() != 'NeuroProbe_Idle' )
			GotoState( 'NeuroProbe_Idle' );
		if( notify )
			Notify( "Stopped" );
	}

	// ------------------------------------------------------------- test 2: sign

	// target NULL: the nearest hostile.
	public function CastSign( sign : ESignType, signName : string, optional target : CActor )
	{
		var witcher : W3PlayerWitcher;
		var enemy	: CActor;
		var refresh : string;

		if( CiriCant( "Signs" ) )
			return;
		witcher = GetWitcherPlayer();
		if( sign == ST_Quen && witcher.IsQuenActive( false ) )
			refresh = " (Quen was still up: that refreshed it)";
		enemy = target;
		if( !enemy && fightTarget && fightTarget.IsAlive() )
			enemy = fightTarget;
		if( !enemy )
			enemy = NearestAttacker( 25.0, NULL );
		Acted();
		if( !thePlayer.HasStaminaToUseSkill( SignEnumToSkillEnum( sign ), false ) )
		{
			witcher.SetEquippedSign( sign );		// ready for when stamina is back
			Notify( "Not enough stamina for " + signName + " (" + Pct( thePlayer.GetStatPercents( BCS_Stamina ) ) + "): guard or dodge while it refills" );
			return;
		}
		fightPauseUntil = Now() + 1.2;

		if( enemy )
		{
			AimAt( enemy );
			NPLog( "sign_target", "enemy=" + NPClean( enemy.GetDisplayName() ) + ";dist=" + NPF( VecDistance( thePlayer.GetWorldPosition(), enemy.GetWorldPosition() ) ) + ";angle=" + NPF( AngleTo( enemy ) ) + ";hp=" + NPF( enemy.GetHealthPercents() ) );
		}
		else
		{
			NPLog( "sign_target", "enemy=none" );
		}

		witcher.SetEquippedSign( sign );
		thePlayer.SetupCombatAction( EBAT_CastSign, BS_Pressed );
		headingOverride = false;
		if( enemy )
			Notify( "Cast " + signName + " at " + Label( enemy ) + refresh );
		else
			Notify( "Cast " + signName + " (no enemy nearby)" + refresh );
		NPLog( "sign_cast", "sign=" + signName + ";equipped=" + IntToString( (int)witcher.GetEquippedSign() ) + ";stamina=" + NPF( thePlayer.GetStatPercents( BCS_Stamina ) ) );
	}

	// ------------------------------------------------------------ test 3: guard

	public function SetGuard( enable : bool )
	{
		var fighting : CActor;

		Acted();
		if( enable && GetCurrentStateName() == 'NeuroProbe_Fight' )
		{
			fighting = fightTarget;
			StopAll( false );
			if( fighting )
				Notify( "Guarding, stopped attacking " + Label( fighting ) );
		}
		thePlayer.SetGuarded( enable );
		if( enable )
			thePlayer.OnPerformGuard();
		if( enable )
			Notify( "Guard up" );
		else
			Notify( "Guard down" );
		NPLog( "guard_set", "on=" + NPBool( enable ) + ";isGuarded=" + NPBool( thePlayer.IsGuarded() ) + ";state=" + NameToString( thePlayer.GetCurrentStateName() ) );
	}

	// --------------------------------------------------------- test 4: dialogue

	public function ChooseDialogue( index : int )
	{
		var hud		: CR4ScriptedHud;
		var module	: CR4HudModuleDialog;

		hud = (CR4ScriptedHud)theGame.GetHud();
		if( hud )
			module = hud.GetDialogModule();

		if( !module )
		{
			Notify( "Dialogue: no dialog module" );
			return;
		}
		if( index < 0 || index >= lastChoiceCount )
		{
			Notify( "Dialogue: no option " + IntToString( index ) + ". " + ChoicesText() );
			return;
		}

		NPLog( "dialog_choose", "index=" + IntToString( index ) );
		// Like the UI: highlight the option, then accept it. Accepting alone played the
		// highlighted option (option 0 by default) instead of the chosen one.
		module.OnDialogOptionSelected( index );
		module.OnDialogOptionAccepted( index );
	}

	// ----------------------------------------------------------- combat
	// Neuro picks the move, the game plays it. Nothing here fights on its own: no auto-dodge,
	// no auto-parry. Time slows only while a visible enemy winds up an attack on Geralt.

	public function Label( a : CActor ) : string
	{
		return NPClean( a.GetDisplayName() ) + " [" + IntToString( IdOf( a ) ) + "]";
	}

	public function Pct( f : float ) : string
	{
		return FloatToStringPrec( f * 100.0, 0 ) + "%";
	}

	// rel = AngleDistance( heading to them, Geralt's heading ): positive is to his left.
	public function SideText( rel : float ) : string
	{
		if( rel > -45.0 && rel < 45.0 )
			return "in front";
		if( rel >= 135.0 || rel <= -135.0 )
			return "behind";
		if( rel > 0 )
			return "on the left";
		return "on the right";
	}

	public function SideOf( a : CActor ) : string
	{
		var toA : Vector;
		toA = a.GetWorldPosition() - thePlayer.GetWorldPosition();
		return SideText( AngleDistance( VecHeading( toA ), thePlayer.GetHeading() ) );
	}

	public function SignText( sign : ESignType ) : string
	{
		switch( sign )
		{
			case ST_Aard:	return "Aard";
			case ST_Yrden:	return "Yrden";
			case ST_Igni:	return "Igni";
			case ST_Quen:	return "Quen";
			case ST_Axii:	return "Axii";
		}
		return "none";
	}

	public function WeaponText() : string
	{
		var w : EPlayerWeapon;

		if( !thePlayer.HasWeaponDrawn( false ) )
			return "swords sheathed";
		w = thePlayer.GetCurrentMeleeWeaponType();
		if( w == PW_Silver )
			return "silver sword drawn";
		if( w == PW_Steel )
			return "steel sword drawn";
		return "fists";
	}

	public function EnemiesText( range : float ) : string
	{
		var actors	: array< CActor >;
		var lines	: array< string >;
		var scores	: array< float >;
		var i		: int;
		var d		: float;
		var line	: string;
		var npc		: CNewNPC;

		actors = GetActorsInRange( thePlayer, range, 40, '', true );
		for( i = 0; i < actors.Size(); i += 1 )
		{
			if( actors[i] == thePlayer || !actors[i].IsAlive() || actors[i].GetAttitude( thePlayer ) != AIA_Hostile )
				continue;
			d = VecDistance2D( thePlayer.GetWorldPosition(), actors[i].GetWorldPosition() );
			line = Label( actors[i] ) + MonsterKind( actors[i] );
			npc = (CNewNPC)actors[i];
			if( npc )
				line += " Lvl " + IntToString( npc.GetLevel() );
			line += ", HP " + Pct( actors[i].GetHealthPercents() ) + ", " + FloatToStringPrec( d, 0 ) + " m " + SideOf( actors[i] );
			if( IsFlyingActor( actors[i] ) )
				line += " [Flying]";
			line += EffectsText( actors[i] );
			if( hardHitters.Contains( actors[i] ) )
				line += " [Hits hard]";
			if( EntryForName( NPClean( actors[i].GetDisplayName() ) ) )
				line += " [Bestiary]";
			if( actors[i] == windupNpc )
				line += ", ATTACKING NOW";
			else if( actors[i].GetTarget() == thePlayer )
				line += ", after Geralt";
			lines.PushBack( line );
			scores.PushBack( -d );
		}
		return SortedText( lines, scores, "No enemies nearby", "enemies" );
	}

	// " [Knocked down, Burning]": what's on an enemy that changes the next move. Fixed order,
	// one label per group (a stagger and a long stagger are both just "Staggered").
	public function EffectsText( a : CActor ) : string
	{
		var t : string;

		if( a.HasBuff( EET_Frozen ) )
			t += ", Frozen";
		if( a.HasBuff( EET_Knockdown ) || a.HasBuff( EET_HeavyKnockdown ) )
			t += ", Knocked down";
		if( a.HasBuff( EET_Stagger ) || a.HasBuff( EET_LongStagger ) )
			t += ", Staggered";
		if( a.HasBuff( EET_Confusion ) || a.HasBuff( EET_AxiiGuardMe ) )
			t += ", Axii'd";
		if( a.HasBuff( EET_Burning ) )
			t += ", Burning";
		if( a.HasBuff( EET_Slowdown ) )
			t += ", Slowed";
		if( a.HasBuff( EET_Immobilized ) )
			t += ", Immobilized";
		if( a.HasBuff( EET_Blindness ) )
			t += ", Blinded";
		if( t == "" )
			return "";
		return " [" + StrAfterFirst( t, ", " ) + "]";
	}

	public function QuenText() : string
	{
		if( !IsCiri() && GetWitcherPlayer().IsQuenActive( false ) )
			return ", Quen up";
		return "";
	}

	// Added to "couldn't reach": what she can do about an enemy out of sword range.
	public function UnreachHint( a : CActor ) : string
	{
		if( HasCrossbow() )
			return ": shoot it with neuro_shoot(" + IntToString( IdOf( a ) ) + ")";
		return ": try another target or neuro_retreat()";
	}

	public function PotionSlot( n : int ) : EEquipmentSlots
	{
		switch( n )
		{
			case 1:	return EES_Potion1;
			case 2:	return EES_Potion2;
			case 3:	return EES_Potion3;
			case 4:	return EES_Potion4;
		}
		return EES_InvalidSlot;
	}

	// Alchemy potions are one item with charges (quantity is always 1); bought ones stack.
	public function Charges( inv : CInventoryComponent, item : SItemUniqueId ) : int
	{
		if( inv.IsItemSingletonItem( item ) )
			return inv.SingletonItemGetAmmo( item );
		return inv.GetItemQuantity( item );
	}

	// Quick slot (1-4) with a healing potion Geralt can drink now, 0 if none.
	public function HealSlot() : int
	{
		var witcher : W3PlayerWitcher;
		var inv : CInventoryComponent;
		var item : SItemUniqueId;
		var eff : EEffectType;
		var ab : name;
		var n : int;

		witcher = GetWitcherPlayer();
		inv = witcher.GetInventory();
		for( n = 1; n <= 4; n += 1 )
		{
			if( !witcher.GetItemEquippedOnSlot( PotionSlot( n ), item ) || !inv.IsIdValid( item ) || Charges( inv, item ) <= 0 )
				continue;
			inv.GetPotionItemBuffData( item, eff, ab );
			if( ( eff == EET_Swallow || eff == EET_WhiteRaffardDecoction ) && witcher.ToxicityLowEnoughToDrinkPotion( PotionSlot( n ), item ) )
				return n;
		}
		return 0;
	}

	// Names of quick-slot potions with no charges left, "" if none.
	public function EmptyPotions() : string
	{
		var witcher : W3PlayerWitcher;
		var inv : CInventoryComponent;
		var item : SItemUniqueId;
		var n : int;
		var text : string;

		witcher = GetWitcherPlayer();
		inv = witcher.GetInventory();
		for( n = 1; n <= 4; n += 1 )
		{
			if( witcher.GetItemEquippedOnSlot( PotionSlot( n ), item ) && inv.IsIdValid( item ) && Charges( inv, item ) <= 0 )
			{
				if( text != "" )
					text += ", ";
				text += NPClean( GetLocStringByKeyExt( inv.GetItemLocalizedNameByUniqueID( item ) ) );
			}
		}
		return text;
	}

	// Added to the hit message: what a status effect means, and what to do at low HP.
	public function HitAdvice() : string
	{
		var text : string;
		var n : int;
		var hp : float;

		hp = thePlayer.GetStatPercents( BCS_Vitality );
		if( hp > 0 && hp < 0.15 && !closeCallSaid && thePlayer.IsAlive() )
		{
			closeCallSaid = true;
			text += ". Close call: Geralt at " + Pct( hp ) + "!";
		}

		if( thePlayer.HasBuff( EET_Burning ) )
			text += ". Burning: it keeps hurting for a few seconds";
		if( thePlayer.HasBuff( EET_Poison ) || thePlayer.HasBuff( EET_PoisonCritical ) )
			text += ". Poisoned: Golden Oriole cures it";
		if( thePlayer.HasBuff( EET_Bleeding ) )
			text += ". Bleeding: it keeps hurting, back off a moment";
		if( thePlayer.GetStatPercents( BCS_Vitality ) < 0.35 && Now() - lastLowHp > 10.0 )
		{
			lastLowHp = Now();
			if( !IsCiri() )
				n = HealSlot();
			if( n > 0 )
				text += ". LOW HP: neuro_drink(" + IntToString( n ) + ") heals";
			else if( IsCiri() )
				text += ". LOW HP and Ciri has no potions: neuro_roll(back) dashes clear, or neuro_retreat()";
			else
				text += ". LOW HP and no healing potion ready: neuro_retreat() or neuro_sign(quen) to shield";
		}
		return text;
	}

	// Added to "Combat over": heal up and refill before the next fight.
	public function AfterFightHint() : string
	{
		var text, empty : string;

		if( IsCiri() )
			return "";
		if( thePlayer.GetStatPercents( BCS_Vitality ) < 0.6 )
			text += ". neuro_meditate() heals Geralt before the next fight";
		empty = EmptyPotions();
		if( empty != "" )
			text += ". Out of " + empty + ": meditating refills potions";
		return text;
	}

	// The four quick slots, the same ones the keyboard keys drink from.
	public function PotionsText() : string
	{
		var witcher : W3PlayerWitcher;
		var inv : CInventoryComponent;
		var item : SItemUniqueId;
		var n : int;
		var text : string;

		witcher = GetWitcherPlayer();
		inv = witcher.GetInventory();
		for( n = 1; n <= 4; n += 1 )
		{
			if( witcher.GetItemEquippedOnSlot( PotionSlot( n ), item ) && inv.IsIdValid( item ) )
			{
				text += " " + IntToString( n ) + ": " + NPClean( GetLocStringByKeyExt( inv.GetItemLocalizedNameByUniqueID( item ) ) ) + " x" + IntToString( Charges( inv, item ) );
				if( Charges( inv, item ) <= 0 )
					text += " (empty, meditating refills it)";
				text += ";";
			}
		}
		if( text == "" )
			text = " none in quick slots";
		return "Potions (neuro_drink(n)):" + text + " Toxicity " + Pct( thePlayer.GetStatPercents( BCS_Toxicity ) );
	}

	// Drinks quick slot n (1-4). The game refuses it itself when toxicity is too high.
	public function Drink( n : int )
	{
		var witcher : W3PlayerWitcher;
		var inv : CInventoryComponent;
		var item : SItemUniqueId;
		var nm, warn : string;
		var tox, limit : float;

		witcher = GetWitcherPlayer();
		inv = witcher.GetInventory();
		if( n < 1 || n > 4 || !witcher.GetItemEquippedOnSlot( PotionSlot( n ), item ) || !inv.IsIdValid( item ) )
		{
			Notify( "drink: slot " + IntToString( n ) + " is empty. " + PotionsText() );
			return;
		}
		nm = NPClean( GetLocStringByKeyExt( inv.GetItemLocalizedNameByUniqueID( item ) ) );
		if( Charges( inv, item ) <= 0 )
		{
			Notify( "drink: " + nm + " has no charges left, meditating refills it. " + PotionsText() );
			return;
		}
		if( !witcher.ToxicityLowEnoughToDrinkPotion( PotionSlot( n ), item ) )
		{
			Notify( "drink: toxicity too high for " + nm + " (" + Pct( thePlayer.GetStatPercents( BCS_Toxicity ) ) + "): wait for it to drop, or neuro_meditate()" );
			return;
		}
		// toxicity after this one, as the game adds it (decoctions add an offset too)
		tox = thePlayer.GetStat( BCS_Toxicity, false ) + CalculateAttributeValue( inv.GetItemAttributeValue( item, 'toxicity' ) ) + CalculateAttributeValue( inv.GetItemAttributeValue( item, 'toxicity_offset' ) );
		tox = tox / thePlayer.GetStatMax( BCS_Toxicity );
		limit = witcher.GetToxicityDamageThreshold();
		if( tox >= limit )
			warn = ". Toxicity goes to about " + Pct( tox ) + ": above " + Pct( limit ) + " it hurts Geralt, so hold off on more potions";
		Acted();
		fightPauseUntil = Now() + 1.0;
		Notify( "Drinking " + nm + warn );
		witcher.OnPotionDrinkKeyboardsInput( PotionSlot( n ) );
	}

	public function FistNote() : string
	{
		if( thePlayer.GetCurrentStateName() == 'CombatFists' )
			return "Fistfight: fists only. neuro_attack, neuro_guard and neuro_dodge work; swords, signs and potions don't.<br>";
		return "";
	}

	public function CombatStatus() : string
	{
		if( IsCiri() )
			return FistNote() + "Ciri HP " + Pct( thePlayer.GetStatPercents( BCS_Vitality ) )
				+ ", stamina " + Pct( thePlayer.GetStatPercents( BCS_Stamina ) )
				+ ", guard " + NPBool( thePlayer.IsGuarded() )
				+ ".<br>" + CiriMoves()
				+ "<br>Enemies (neuro_attack(id)):<br>" + EnemiesText( 30.0 );
		return FistNote() + "Geralt HP " + Pct( thePlayer.GetStatPercents( BCS_Vitality ) )
			+ ", stamina " + Pct( thePlayer.GetStatPercents( BCS_Stamina ) )
			+ ", adrenaline " + FloatToStringPrec( thePlayer.GetStat( BCS_Focus ), 1 )
			+ ", " + WeaponText()
			+ ", crossbow " + NPBool( HasCrossbow() )
			+ ", sign " + SignText( GetWitcherPlayer().GetEquippedSign() )
			+ ", guard " + NPBool( thePlayer.IsGuarded() )
			+ QuenText()
			+ ".<br>" + PotionsText() + BombsText()
			+ "<br>Enemies (neuro_attack(id)):<br>" + EnemiesText( 30.0 );
	}

	// Face the enemy for the next combat action: lock target and point the action heading at it.
	public function AimAt( enemy : CActor )
	{
		var toE : Vector;

		if( thePlayer.GetTarget() != enemy )
			thePlayer.ProcessLockTarget( enemy );
		thePlayer.SetSlideTarget( enemy );
		toE = enemy.GetWorldPosition() - thePlayer.GetWorldPosition();
		overrideHeading = VecHeading( toE );
		headingOverride = true;
	}

	// Draws the sword the game itself would pick (silver for monsters). True if a draw started.
	public function DrawFor( enemy : CActor ) : bool
	{
		var w : EPlayerWeapon;

		w = thePlayer.GetMostConvenientMeleeWeapon( enemy );
		if( w != PW_Steel && w != PW_Silver )
			return false;
		if( thePlayer.HasWeaponDrawn( false ) && thePlayer.GetCurrentMeleeWeaponType() == w )
			return false;
		thePlayer.OnEquipMeleeWeapon( w, false );
		return true;
	}

	// kind: 1 steel, 2 silver, 0 whatever suits the nearest enemy
	public function Draw( kind : int )
	{
		var enemy : CActor;

		if( kind == 2 && CiriCant( "The silver sword" ) )
			return;
		if( thePlayer.GetCurrentStateName() == 'CombatFists' )
		{
			Notify( "draw: this is a fistfight, fists only" );
			return;
		}

		if( kind == 1 )
			thePlayer.OnEquipMeleeWeapon( PW_Steel, false );
		else if( kind == 2 )
			thePlayer.OnEquipMeleeWeapon( PW_Silver, false );
		else
		{
			enemy = NearestAttacker( 30.0, NULL );
			if( !DrawFor( enemy ) )
			{
				Notify( "Draw: already holding the right sword (" + WeaponText() + ")" );
				return;
			}
		}
		Notify( "Drawing sword" );
	}

	public function Sheathe()
	{
		thePlayer.OnEquipMeleeWeapon( PW_None, false );
		Notify( "Sheathing sword" );
	}

	// Walks up if far, draws the right sword, then keeps swinging until the enemy dies, Neuro
	// picks another target, or she guards/dodges/rolls/stops. Signs and potions only pause it.
	public function Attack( id : int, heavy : bool )
	{
		var enemy : CActor;
		var d : float;

		if( IsCiri() && !GetCiriPlayer().HasSword() )
		{
			Notify( "attack: Ciri has no sword right now. " + CiriMoves() );
			return;
		}

		if( id < 0 || id >= known.Size() || !known[id] )
		{
			Notify( "attack: unknown id " + IntToString( id ) + ", run neuro_combat first" );
			return;
		}
		enemy = (CActor)known[id];
		if( !enemy || !enemy.IsAlive() )
		{
			Notify( "attack: " + IntToString( id ) + " isn't a living target" );
			return;
		}
		Acted();
		if( GetCurrentStateName() == 'NeuroProbe_Fight' && fightTarget == enemy )
		{
			fightHeavy = heavy;		// same target: just switch light/heavy, keep going
			Notify( "Still attacking " + Label( enemy ) );
			return;
		}

		d = VecDistance2D( thePlayer.GetWorldPosition(), enemy.GetWorldPosition() );
		if( d > 12.0 )
		{
			// far: route there first (doors, obstacles), the walk end hands over to the Fight state
			StartPathWalk( enemy.GetWorldPosition(), 3.0, NPClean( enemy.GetDisplayName() ) );
			walkEntity = enemy;
		}
		else
			StopAll( false );
		fightTarget = enemy;
		fightHeavy = heavy;
		fightPauseUntil = 0;
		Notify( "Attacking " + Label( enemy ) + " until it's dead" );
		if( d <= 12.0 )
			GotoState( 'NeuroProbe_Fight' );
	}

	// dir: 0 back (away from the enemy), 1 left, 2 right, 3 toward. Relative to the
	// current target, else the nearest hostile, else to where Geralt faces.
	public function Evade( dir : int, roll : bool )
	{
		var enemy : CActor;
		var toE : Vector;
		var h : float;
		var what, where : string;
		var player : CR4Player;

		if( GetCurrentStateName() == 'NeuroProbe_Fight' )
			StopAll( false );
		steerActive = false;
		enemy = thePlayer.GetTarget();
		if( !enemy || !enemy.IsAlive() || enemy.GetAttitude( thePlayer ) != AIA_Hostile )
			enemy = NearestAttacker( 15.0, NULL );
		if( enemy )
		{
			toE = enemy.GetWorldPosition() - thePlayer.GetWorldPosition();
			h = VecHeading( toE );
		}
		else
			h = thePlayer.GetHeading();

		if( dir == 1 )		{ h += 90.0;	where = "left"; }
		else if( dir == 2 )	{ h -= 90.0;	where = "right"; }
		else if( dir == 3 )	{ where = "forward"; }
		else				{ h += 180.0;	where = "back"; }
		h = AngleNormalize180( h );

		// the dodge reads both: rawPlayerHeading for where to go, the action heading for the anim
		player = thePlayer;
		player.rawPlayerHeading = h;
		overrideHeading = h;
		headingOverride = true;
		if( IsCiri() )
		{
			// Ciri's own inputs (playerInput.ws OnCbtCiriDodge / OnCbtCiriDash)
			if( roll )
			{
				thePlayer.PushCombatActionOnBuffer( EBAT_Roll, BS_Released );
				what = "Dash ";
			}
			else
			{
				thePlayer.PushCombatActionOnBuffer( EBAT_Ciri_Dodge, BS_Pressed );
				what = "Blink ";
			}
			if( thePlayer.GetBIsCombatActionAllowed() )
				thePlayer.ProcessCombatActionBuffer();
		}
		else if( roll )
		{
			GetWitcherPlayer().EvadePressed( EBAT_Roll );
			what = "Roll ";
		}
		else
		{
			GetWitcherPlayer().EvadePressed( EBAT_Dodge );
			what = "Dodge ";
		}
		headingOverride = false;
		Acted();
		if( enemy )
			Notify( what + where + " from " + Label( enemy ) );
		else
			Notify( what + where );
	}

	// ----------------------------------------------------------- horse
	// Roach reads the raw stick in native code, so it can't be faked like walking. Instead the
	// horse's speed/direction setters are hooked (neuroProbeHooks.ws): while Neuro travels
	// mounted, the walk's own steering (steerHeading, steerSpeed) rides the horse.

	public function RideHint( dist : float ) : string
	{
		if( dist > 250.0 && !thePlayer.IsUsingHorse() && !IsCiri() && !thePlayer.IsInInterior() )
			return " (a long way: neuro_call_horse() and neuro_mount() to ride)";
		return "";
	}

	public function CallHorse()
	{
		if( thePlayer.IsUsingHorse() )
		{
			Notify( "Already on horseback" );
			return;
		}
		if( !thePlayer.IsActionAllowed( EIAB_CallHorse ) || thePlayer.IsInInterior() )
		{
			Notify( "call_horse: the horse can't come here (indoors, or the story doesn't allow it now)" );
			return;
		}
		theGame.OnSpawnPlayerHorse();
		Notify( "Whistled for the horse: it runs over. neuro_mount() once it's here" );
	}

	public function MountHorse()
	{
		var horse : CNewNPC;
		var comp : W3HorseComponent;

		if( thePlayer.IsUsingHorse() )
		{
			Notify( "Already on horseback" );
			return;
		}
		horse = thePlayer.GetHorseWithInventory();
		if( !horse || VecDistance( horse.GetWorldPosition(), thePlayer.GetWorldPosition() ) > 30.0 )
		{
			Notify( "mount: the horse isn't near. neuro_call_horse() whistles for it" );
			return;
		}
		comp = horse.GetHorseComponent();
		if( !comp )
		{
			Notify( "mount: can't ride that horse" );
			return;
		}
		StopAll( false );
		comp.Mount( thePlayer, VMT_ApproachAndMount, EVS_driver_slot );
		Notify( "Mounting " + NPClean( horse.GetDisplayName() ) + ". Travel and walks now ride; neuro_gallop(true) for full speed, neuro_dismount() to get off" );
	}

	public function DismountHorse()
	{
		var comp : W3HorseComponent;

		comp = thePlayer.GetUsedHorseComponent();
		if( !comp || !thePlayer.IsUsingHorse() )
		{
			Notify( "dismount: not riding" );
			return;
		}
		StopAll( false );
		// the real dismount key: every script route (IssueCommandToDismount, the horse's own
		// OnHorseDismount, the quests' instant stop) left Geralt in the saddle, one froze the horse
		pressKey = "dismount";
		Notify( "Getting off the horse" );
	}

	// Every frame: give the horse its direction and speed (the hooks swap in Neuro's values).
	public function HorseTick()
	{
		var comp : W3HorseComponent;

		if( !steerActive || !thePlayer.IsUsingHorse() )
			return;
		comp = thePlayer.GetUsedHorseComponent();
		if( !comp )
			return;
		comp.InternalSetDirection( 0.0 );
		comp.InternalSetRotation( 0.0 );
		comp.InternalSetSpeed( 0.0 );
	}

	// ----------------------------------------------------------- supplies

	public function Eat( n : int )
	{
		var id : SItemUniqueId;
		var nm : string;

		if( !InvItemById( n, id ) )
			return;
		nm = ItemName( id );
		if( !thePlayer.GetInventory().IsItemFood( id ) )
		{
			Notify( "eat: " + nm + " isn't food or drink" );
			return;
		}
		if( GetWitcherPlayer().ConsumeItem( id ) )
			Notify( "Geralt eats " + nm + ": HP refills slowly for a while. HP " + Pct( thePlayer.GetStatPercents( BCS_Vitality ) ) );
		else
			Notify( "Can't eat " + nm + " right now" );
	}

	// Blade oils stay on the sword. sword: steel or silver; empty = what the oil is made for.
	public function Oil( n : int, sword : name )
	{
		var id, target : SItemUniqueId;
		var inv : CInventoryComponent;
		var slot : EEquipmentSlots;
		var nm : string;

		if( !InvItemById( n, id ) )
			return;
		inv = thePlayer.GetInventory();
		nm = ItemName( id );
		if( !inv.IsItemOil( id ) )
		{
			Notify( "oil: " + nm + " isn't a blade oil" );
			return;
		}
		slot = EES_SilverSword;
		if( sword == 'steel' || ( sword == '' && inv.ItemHasTag( id, 'SteelOil' ) && !inv.ItemHasTag( id, 'SilverOil' ) ) )
			slot = EES_SteelSword;
		if( !GetWitcherPlayer().GetItemEquippedOnSlot( slot, target ) || !inv.IsIdValid( target ) )
		{
			Notify( "oil: no sword equipped for it" );
			return;
		}
		if( GetWitcherPlayer().ApplyOil( id, target ) )
			Notify( "Applied " + nm + " to " + ItemName( target ) + ": more damage against the monsters it's made for" );
		else
			Notify( "Couldn't apply " + nm + " to " + ItemName( target ) + " (try the other sword: neuro_oil(" + IntToString( n ) + ", steel or silver))" );
	}

	// Runes go into swords, glyphs into armor. Permanent.
	public function Rune( r : int, n : int )
	{
		var rune, item : SItemUniqueId;
		var inv : CInventoryComponent;
		var free : int;
		var nm : string;

		if( !InvItemById( r, rune ) || !InvItemById( n, item ) )
			return;
		inv = thePlayer.GetInventory();
		nm = ItemName( rune );
		if( !inv.IsItemUpgrade( rune ) )
		{
			Notify( "rune: " + nm + " isn't a rune or glyph" );
			return;
		}
		free = inv.GetItemEnhancementSlotsCount( item ) - inv.GetItemEnhancementCount( item );
		if( free <= 0 )
		{
			Notify( "rune: " + ItemName( item ) + " has no free socket" );
			return;
		}
		if( inv.EnhanceItemScript( item, rune ) )
			Notify( "Socketed " + nm + " into " + ItemName( item ) + " for good (" + IntToString( free - 1 ) + " sockets left)" );
		else
			Notify( "rune: that doesn't fit (runes go into swords, glyphs into armor)" );
	}

	public function QuickSlot( n : int, slot : int )
	{
		var id : SItemUniqueId;

		if( slot < 1 || slot > 4 )
		{
			Notify( "quickslot: slots are 1 to 4" );
			return;
		}
		if( !InvItemById( n, id ) )
			return;
		if( GetWitcherPlayer().EquipItemInGivenSlot( id, PotionSlot( slot ), false ) )
			Notify( "Put " + ItemName( id ) + " in quick slot " + IntToString( slot ) + ". " + PotionsText() );
		else
			Notify( "quickslot: only potions, food and drinks go there" );
	}

	// ----------------------------------------------------------- crafting

	public function Craftsman( out comp : W3CraftsmanComponent ) : CNewNPC
	{
		var actors : array< CActor >;
		var npc : CNewNPC;
		var c : W3CraftsmanComponent;
		var i : int;

		actors = GetActorsInRange( thePlayer, 8.0, 20, '', true );
		for( i = 0; i < actors.Size(); i += 1 )
		{
			npc = (CNewNPC)actors[i];
			if( !npc || !npc.IsAlive() )
				continue;
			c = (W3CraftsmanComponent)npc.GetComponentByClassName( 'W3CraftsmanComponent' );
			if( c )
			{
				comp = c;
				return npc;
			}
		}
		return NULL;
	}

	public function CraftText() : string
	{
		var comp : W3CraftsmanComponent;
		var npc : CNewNPC;
		var mgr : W3CraftingManager;
		var names : array< name >;
		var schem : SCraftingSchematic;
		var exc : ECraftingException;
		var i, missing, other : int;
		var text, line : string;

		npc = Craftsman( comp );
		if( !npc )
			return "crafts: stand next to a blacksmith or armorer first (neuro_talk_name(blacksmith))";
		mgr = new W3CraftingManager in this;
		mgr.Init( comp );
		names = GetWitcherPlayer().GetCraftingSchematicsNames();
		craftNames.Clear();
		for( i = 0; i < names.Size(); i += 1 )
		{
			exc = mgr.CanCraftSchematic( names[i], true );
			if( exc == ECE_TooFewIngredients || exc == ECE_MissingIngredient )
			{
				missing += 1;
				continue;
			}
			if( exc != ECE_NoException && exc != ECE_NotEnoughMoney )
			{
				other += 1;		// another craftsman's trade, or a better one needed
				continue;
			}
			mgr.GetSchematic( names[i], schem );
			craftNames.PushBack( names[i] );
			line = "<br>[" + IntToString( craftNames.Size() - 1 ) + "] " + NPClean( GetLocStringByKeyExt( thePlayer.GetInventory().GetItemLocalizedNameByName( schem.craftedItemName ) ) ) + ", " + IntToString( mgr.GetCraftingCost( names[i] ) ) + " crowns";
			if( exc == ECE_NotEnoughMoney )
				line += " (not enough money)";
			text += line;
		}
		delete mgr;
		if( text == "" )
			text = "<br>Nothing " + NPClean( npc.GetDisplayName() ) + " can make from Geralt's diagrams right now";
		if( missing > 0 )
			text += "<br>(" + IntToString( missing ) + " more diagrams need materials Geralt doesn't have)";
		if( other > 0 )
			text += "<br>(" + IntToString( other ) + " more need another kind of craftsman or a master)";
		return "Crafting with " + NPClean( npc.GetDisplayName() ) + " (neuro_craft(id)), " + IntToString( thePlayer.GetMoney() ) + " crowns:" + text;
	}

	public function Craft( n : int )
	{
		var comp : W3CraftsmanComponent;
		var npc : CNewNPC;
		var mgr : W3CraftingManager;
		var item : SItemUniqueId;
		var exc : ECraftingException;

		if( n < 0 || n >= craftNames.Size() )
		{
			Notify( "craft: no " + IntToString( n ) + ", list them with neuro_crafts() first" );
			return;
		}
		npc = Craftsman( comp );
		if( !npc )
		{
			Notify( "craft: the craftsman isn't next to Geralt any more" );
			return;
		}
		mgr = new W3CraftingManager in this;
		mgr.Init( comp );
		exc = mgr.Craft( craftNames[n], item );
		delete mgr;
		if( exc == ECE_NoException )
			Notify( "Crafted " + ItemName( item ) + BetterGearText() );
		else if( exc == ECE_NotEnoughMoney )
			Notify( "craft: not enough money" );
		else
			Notify( "craft: can't make it now (materials or craftsman changed). " + CraftText() );
	}

	// ----------------------------------------------------------- sneaking

	public function Sneak( on : bool )
	{
		sneakOn = on;
		lastSneakText = "";
		if( on )
			Notify( "Sneaking: walking slowly, and Neuro hears who faces Geralt. Stay out of their sight" );
		else
			Notify( "Stopped sneaking" );
	}

	// Every 2 s while sneaking: who nearby faces Geralt (a rough view cone; no line-of-sight test).
	// A wall, house or rock between two people (head-height ray, 1.6 m: passes over tables and low fences).
	public function SightBlocked( a : Vector, b : Vector ) : bool
	{
		var hit, normal : Vector;

		a.Z += 1.6;
		b.Z += 1.6;
		return theGame.GetWorld().StaticTrace( a, b, hit, normal );
	}

	public function SneakTick()
	{
		var actors : array< CActor >;
		var npc : CNewNPC;
		var toMe : Vector;
		var i : int;
		var text : string;

		if( Now() - lastSneak < 2.0 )
			return;
		lastSneak = Now();
		actors = GetActorsInRange( thePlayer, 20.0, 30, '', true );
		for( i = 0; i < actors.Size(); i += 1 )
		{
			npc = (CNewNPC)actors[i];
			if( !npc || !npc.IsAlive() || npc.IsHorse() || npc.GetAttitude( thePlayer ) == AIA_Friendly )
				continue;
			toMe = thePlayer.GetWorldPosition() - npc.GetWorldPosition();
			if( AbsF( AngleDistance( VecHeading( toMe ), npc.GetHeading() ) ) > 50.0 )
				continue;
			// facing him but behind a wall or a house: can't see him
			if( SightBlocked( npc.GetWorldPosition(), thePlayer.GetWorldPosition() ) )
				continue;
			if( text != "" )
				text += ", ";
			text += Label( npc ) + " " + FloatToStringPrec( VecLength2D( toMe ), 0 ) + " m " + SideOf( npc );
		}
		if( text != "" && text != lastSneakText )
			Notify( "Sneaking: looking toward Geralt now: " + text + ". Wait or go around them" );
		lastSneakText = text;
	}

	// ----------------------------------------------------------- objects
	// Levers, doors, items to pick up, things to examine. Their effects run in native code when the
	// interact key is pressed, so the bridge presses it (pressKey) once Geralt stands at the object.

	public function InteractionName( e : CGameplayEntity ) : string
	{
		var comps : array< CComponent >;
		var ic : CInteractionComponent;
		var i : int;

		comps = e.GetComponentsByClassName( 'CInteractionComponent' );
		for( i = 0; i < comps.Size(); i += 1 )
		{
			ic = (CInteractionComponent)comps[i];
			if( ic && ic.IsEnabled() )
				return ic.GetActionName();
		}
		return "";
	}

	public function InteractionLabel( e : CGameplayEntity ) : string
	{
		var comps : array< CComponent >;
		var ic : CInteractionComponent;
		var i : int;

		comps = e.GetComponentsByClassName( 'CInteractionComponent' );
		for( i = 0; i < comps.Size(); i += 1 )
		{
			ic = (CInteractionComponent)comps[i];
			if( ic && ic.IsEnabled() )
				return NPClean( GetLocStringByKeyExt( ic.GetInteractionFriendlyName() ) );
		}
		return "";
	}

	public function ObjectsText( range : float ) : string
	{
		var ents : array< CGameplayEntity >;
		var lines : array< string >;
		var scores : array< float >;
		var e : CGameplayEntity;
		var i : int;
		var act, nm : string;
		var d : float;

		if( range <= 0 )
			range = 12.0;
		FindGameplayEntitiesInRange( ents, thePlayer, range, 60, '', 0, NULL, 'CGameplayEntity' );
		for( i = 0; i < ents.Size(); i += 1 )
		{
			e = ents[i];
			if( (CActor)e || (W3Container)e )
				continue;		// people: neuro_talk; containers: neuro_loot
			act = InteractionName( e );
			if( act == "" )
				continue;
			nm = NPClean( e.GetDisplayName() );
			if( nm == "" )
				nm = InteractionLabel( e );		// signposts, levers: no display name, but the prompt has one
			if( nm == "" )
				nm = "object";
			d = VecDistance( thePlayer.GetWorldPosition(), e.GetWorldPosition() );
			lines.PushBack( "[" + IntToString( IdOf( e ) ) + "] " + nm + ": " + act + ", " + FloatToStringPrec( d, 0 ) + " m " + SideOfPos( e.GetWorldPosition() ) );
			scores.PushBack( -d );
		}
		return SortedText( lines, scores, "No levers, doors or other usable objects nearby", "objects" );
	}

	public function Use( n : int )
	{
		var e : CGameplayEntity;

		if( n < 0 || n >= known.Size() || !known[n] )
		{
			Notify( "use: unknown id " + IntToString( n ) + ", neuro_objects() lists them" );
			return;
		}
		e = known[n];
		if( VecDistance2D( thePlayer.GetWorldPosition(), e.GetWorldPosition() ) <= 1.8 )
		{
			UseNow( e );
			return;
		}
		StartPathWalk( e.GetWorldPosition(), 1.2, "the " + InteractionName( e ) + " spot" );
		useTarget = e;		// after StartPathWalk: it clears targets
	}

	public function UseNow( e : CGameplayEntity )
	{
		useTarget = NULL;
		Interact();
	}

	// Press the interact key for whatever prompt the game shows now.
	public function Interact()
	{
		var ic : CInteractionComponent;

		ic = theGame.GetInteractionsManager().GetActiveInteraction();
		if( !ic )
		{
			Notify( "interact: nothing to use right in front of Geralt (step closer or turn: neuro_objects() lists what's around)" );
			return;
		}
		pressKey = "interact";
		Notify( "Using: " + NPClean( GetLocStringByKeyExt( ic.GetInteractionFriendlyName() ) ) );
	}

	// ----------------------------------------------------------- stuck spots
	// Kept across walks (a blocked back door stays blocked), forgotten after 10 minutes (an NPC
	// standing in a doorway moves on) and on loading.

	public function RememberStuckSpot( p : Vector )
	{
		if( stuckSpots.Size() >= 40 )
		{
			stuckSpots.Erase( 0 );
			stuckTimes.Erase( 0 );
		}
		stuckSpots.PushBack( p );
		stuckTimes.PushBack( WallNow() );
	}

	public function ForgetOldStuckSpots()
	{
		while( stuckTimes.Size() > 0 && WallNow() - stuckTimes[0] > 600.0 )
		{
			stuckSpots.Erase( 0 );
			stuckTimes.Erase( 0 );
		}
	}

	// ----------------------------------------------------------- Ciri
	// The story switches to Ciri at times. thePlayer is then a W3ReplacerCiri and
	// GetWitcherPlayer() is NULL: Geralt's commands refuse instead of failing silently.

	public function IsCiri() : bool
	{
		return thePlayer && thePlayer.IsCiri();
	}

	public function CiriCant( what : string ) : bool
	{
		if( !IsCiri() )
			return false;
		Notify( what + ": that's Geralt's, and Neuro is playing Ciri right now. " + CiriMoves(), true );
		return true;
	}

	public function CiriMoves() : string
	{
		var ciri : W3ReplacerCiri;
		var t : string;

		ciri = GetCiriPlayer();
		if( !ciri )
			return "";
		if( !ciri.HasSword() )
			return "Ciri has no sword here: neuro_dodge(dir) blinks a short way, neuro_roll(dir) dashes, neuro_retreat() runs";
		t = "Ciri's moves: neuro_attack(id) with her sword, neuro_guard(true) parries, neuro_dodge(dir) blinks a short way, neuro_roll(dir) dashes further";
		if( ciri.HasAbility( 'CiriBlink' ) )
			t += ", neuro_blink(id) teleports to strike every enemy near that one (costs stamina)";
		if( ciri.HasAbility( 'CiriCharge' ) )
			t += ", neuro_charge(id) a charged lunge (costs stamina)";
		return t + ". Stamina refills over time and with hits";
	}

	// Every frame: tell Neuro when the story hands the game to Ciri or back. (In OnSpawned
	// thePlayer is still the old character, seen in testing.)
	public function CiriSwitchTick()
	{
		if( !thePlayer || IsCiri() == wasCiri )
			return;
		wasCiri = IsCiri();
		if( wasCiri )
			Notify( "The story switched to Ciri: Neuro plays her now. " + CiriMoves() + ". Signs, potions, items, skills, shops and meditation are Geralt's and come back when the story returns to him", true );
		else
			Notify( "Back to Geralt: all his commands work again" );
	}

	// Blink strike (heavy false) or charged lunge (heavy true): press now, CombatTick lets go.
	public function CiriSpecial( id : int, heavy : bool )
	{
		var ciri : W3ReplacerCiri;
		var enemy : CActor;
		var act : EBufferActionType;
		var hold : float;
		var what : string;

		ciri = GetCiriPlayer();
		what = "blink";
		if( heavy )
			what = "charge";
		if( !ciri )
		{
			Notify( what + ": only Ciri can do that" );
			return;
		}
		if( !ciri.HasSword() )
		{
			Notify( what + ": Ciri has no sword right now" );
			return;
		}
		if( ( heavy && !ciri.HasAbility( 'CiriCharge' ) ) || ( !heavy && !ciri.HasAbility( 'CiriBlink' ) ) )
		{
			Notify( what + ": Ciri can't do that yet at this point in the story. " + CiriMoves() );
			return;
		}
		if( !ciri.HasStaminaForSpecialAction( true ) )
		{
			Notify( what + ": not enough stamina (" + Pct( ciri.GetStatPercents( BCS_Stamina ) ) + "). It refills over time and with hits" );
			return;
		}
		if( id >= 0 && id < known.Size() )
			enemy = (CActor)known[id];
		if( !enemy || !enemy.IsAlive() )
			enemy = NearestAttacker( 15.0, NULL );
		Acted();
		if( enemy )
			AimAt( enemy );
		if( heavy )
		{
			act = EBAT_Ciri_SpecialAttack_Heavy;
			hold = 1.0;
		}
		else
		{
			act = EBAT_Ciri_SpecialAttack;
			// the strike radius grows 8 m/s from 1.5 m while held (ciri_combat.ws): hold just long enough
			hold = 0.3;
			if( enemy )
				hold = ClampF( ( VecDistance( thePlayer.GetWorldPosition(), enemy.GetWorldPosition() ) - 1.5 ) / 8.0 + 0.2, 0.3, 1.4 );
			thePlayer.PrepareToAttack();
		}
		fightPauseUntil = Now() + hold + 1.5;		// a running attack loop waits for it
		thePlayer.PushCombatActionOnBuffer( act, BS_Pressed );
		thePlayer.ProcessCombatActionBuffer();
		ciriReleaseAction = act;
		ciriReleaseAt = Now() + hold;
		headingOverride = false;
		if( enemy )
			Notify( "Ciri: " + what + " at " + Label( enemy ) );
		else
			Notify( "Ciri: " + what + " (no enemy near)" );
	}

	// Every frame: let go of a held special attack button.
	public function CiriReleaseTick()
	{
		if( ciriReleaseAt <= 0 || Now() < ciriReleaseAt )
			return;
		ciriReleaseAt = 0;
		if( thePlayer.GetCombatAction() == ciriReleaseAction && thePlayer.GetBehaviorVariable( 'isPerformingSpecialAttack' ) != 0 )
		{
			thePlayer.PushCombatActionOnBuffer( ciriReleaseAction, BS_Released );
			thePlayer.ProcessCombatActionBuffer();
		}
	}

	// ----------------------------------------------------------- bridge
	// The debug port only returns what an exec logs, so the bridge polls. 'after' is the last
	// number it has whole (those count as delivered), 'off' how much of the next one it has.
	// A reply holds about 2 KB and silently drops lines that don't fit (seen in testing), so:
	// state first, then entries in chunks "seq|offset|length|text" within a budget.
	public function Poll( after : int, off : int )
	{
		var i, used, n, len : int;

		if( after > notifySeq )
		{
			after = 0;		// the probe was reset (new session): its numbers start over
			off = 0;
		}
		SyncKinds();
		while( outSeq.Size() > 0 && outSeq[0] <= after )
		{
			outSeq.Erase( 0 );
			outText.Erase( 0 );
			outKind.Erase( 0 );
		}
		NPLog( "state", StateText() + ",out=" + IntToString( outSeq.Size() ) + ",press=" + pressKey );
		pressKey = "";
		for( i = 0; i < outSeq.Size() && used < 1300; i += 1 )
		{
			// the bridge's offset belongs to the notification sent in part last time; numbers can have
			// gaps (stale ones dropped), so match that one, not after + 1
			if( i > 0 || outSeq[i] != pollPartSeq )
				off = 0;
			len = StrLen( outText[i] );
			off = Min( off, len );
			n = Min( len - off, 1300 - used );
			NPLog( "out", IntToString( outSeq[i] ) + "|" + IntToString( off ) + "|" + IntToString( len ) + "|" + StrMid( outText[i], off, n ) );
			used += n + 40;		// the line's own prefix counts too
			if( off + n < len )
			{
				pollPartSeq = outSeq[i];
				break;
			}
		}
	}

	public function StateText() : string
	{
		var root, cur : CR4MenuBase;
		var s, menu : string;
		var loot, shop, stash, gwent, deck, book : bool;
		var heal : int;

		root = (CR4MenuBase)theGame.GetGuiManager().GetRootMenu();
		menu = "none";
		if( root )
		{
			menu = NameToString( root.GetMenuName() );
			cur = root.GetLastChild();
			if( cur )
				menu += "/" + NameToString( cur.GetMenuName() );
			if( root.GetMenuName() == 'PopupMenu' && (BookPopupFeedback)root.GetMenuInitData() )
				book = true;
		}
		if( GetLootPopup() )
			loot = true;
		if( ShopMenu() )
			shop = true;
		if( StashMenu() )
			stash = true;
		if( NPGwentGameMenu() )
			gwent = true;
		if( NPGwentDeckMenu() )
			deck = true;
		s = "seq=" + IntToString( notifySeq );
		if( IsCiri() )
			s += ",player=ciri";
		else
			s += ",player=geralt";
		s += ",alive=" + NPBool( thePlayer.IsAlive() );
		s += ",hp=" + FloatToStringPrec( thePlayer.GetStatPercents( BCS_Vitality ), 3 );
		s += ",swarm=" + NPBool( thePlayer.HasBuff( EET_Swarm ) );
		if( !IsCiri() )
			heal = HealSlot();
		s += ",heal=" + IntToString( heal );
		s += ",combat=" + NPBool( thePlayer.IsInCombat() );
		s += ",threat=" + NPBool( threatPending );
		s += ",scene=" + NPBool( theGame.IsDialogOrCutscenePlaying() );
		s += ",choices=" + NPBool( theGame.IsDialogOrCutscenePlaying() && choiceTexts.Size() > 0 );
		s += ",loot=" + NPBool( loot );
		s += ",shop=" + NPBool( shop );
		s += ",stash=" + NPBool( stash );
		s += ",gwent=" + NPBool( gwent );
		s += ",deck=" + NPBool( deck );
		s += ",book=" + NPBool( book );
		s += ",tutorial=" + NPBool( TutorialOpen() );
		s += ",popup=" + PopupState();
		s += ",menu=" + menu;
		s += ",task=" + NameToString( GetCurrentStateName() );
		if( GetCurrentStateName() == 'NeuroProbe_Fight' )
			s += ",stance=" + IntToString( fightStance );
		if( GetCurrentStateName() == 'NeuroProbe_Walk' )
			s += ",goal=" + FloatToStringPrec( VecDistance2D( thePlayer.GetWorldPosition(), walkTarget ), 0 ) + ",route=" + routeSource;
		return s;
	}

	// From the pre-attack hook: an enemy targeting Geralt started its wind-up.
	public function OnWindUp( npc : CActor, parryable : bool, dodgeable : bool )
	{
		var toN, camDir : Vector;
		var d, camRel, scale : float;
		var advice : string;

		toN = npc.GetWorldPosition() - thePlayer.GetWorldPosition();
		d = VecLength2D( toN );
		if( d > 10.0 )
			return;
		lastWindNpc = npc;
		lastWindAt = Now();
		if( parryable && dodgeable )
			advice = "guard to parry, or dodge";
		else if( dodgeable )
			advice = "can't be parried: dodge or roll";
		else if( parryable )
			advice = "can't be dodged: guard";
		else
			advice = "unblockable: roll away";
		if( WarnAllowed( npc ) )
			Notify( Label( npc ) + " winds up an attack " + SideOf( npc ) + ", " + FloatToStringPrec( d, 1 ) + " m: " + advice, false, 'windup' );

		// slow time only for what chat can see too
		camDir = theCamera.GetCameraDirection();
		camRel = AbsF( AngleDistance( VecHeading( toN ), VecHeading( camDir ) ) );
		if( camRel < 60.0 && !windupOff && !threatPending )
		{
			scale = windupScale;
			if( scale <= 0 )
				scale = 0.15;
			windupNpc = npc;
			windupSince = WallNow();
			SetSlowMo( scale );
		}
	}

	public function WarnAllowed( npc : CActor ) : bool
	{
		var i : int;

		for( i = warnNpcs.Size() - 1; i >= 0; i -= 1 )
		{
			if( Now() - warnTimes[i] > 10.0 )
			{
				warnNpcs.Erase( i );
				warnTimes.Erase( i );
			}
		}
		// at most one warning per enemy every 6 s and one overall every 2.5 s: ghouls swing every
		// 2-3 s and four of them otherwise fill the whole feed with wind-ups (seen in testing)
		for( i = 0; i < warnTimes.Size(); i += 1 )
			if( Now() - warnTimes[i] < 2.5 )
				return false;
		i = warnNpcs.FindFirst( npc );
		if( i >= 0 && Now() - warnTimes[i] < 6.0 )
			return false;
		if( i >= 0 )
			warnTimes[i] = Now();
		else
		{
			warnNpcs.PushBack( npc );
			warnTimes.PushBack( Now() );
		}
		return true;
	}

	public function OnWindUpEnd( npc : CActor )
	{
		if( npc == windupNpc )
			EndWindup();
	}

	public function EndWindup()
	{
		if( windupNpc )
		{
			windupNpc = NULL;
			SetSlowMo( 1.0 );
		}
	}

	// Every frame (locomotion hook): slow-mo safety cap, and combat start/end for Neuro.
	// Damage over time that no enemy deals (a looted beehive's bees, fire, poison, bleeding): the hit
	// messages name no attacker for these, and a session lost Geralt to bees that way.
	public function PassiveHurt() : string
	{
		if( thePlayer.HasBuff( EET_Swarm ) )
			return "Geralt is being stung by a bee swarm from a beehive: use neuro_escape_hazard immediately to run away";
		if( thePlayer.HasBuff( EET_Burning ) )
			return "Geralt is on fire: move away from the flames";
		if( thePlayer.HasBuff( EET_Poison ) || thePlayer.HasBuff( EET_PoisonCritical ) )
			return "Geralt is poisoned: Golden Oriole cures it";
		if( thePlayer.HasBuff( EET_Bleeding ) )
			return "Geralt is bleeding: back off and heal until it stops";
		return "";
	}

	public function CombatTick()
	{
		var inCombat : bool;
		var hurt : string;

		// warn when it starts, then every 10 s while it lasts
		hurt = PassiveHurt();
		if( hurt == "" )
			passiveKind = "";
		else if( hurt != passiveKind || Now() - passiveWarnAt > 10.0 )
		{
			passiveKind = hurt;
			passiveWarnAt = Now();
			Notify( "WARNING: " + hurt + ". HP " + Pct( thePlayer.GetStatPercents( BCS_Vitality ) ), false, 'passive' );
		}

		// engine time is real time, so this caps slow-mo at 4 real seconds
		if( windupNpc && ( WallNow() - windupSince > 4.0 || !windupNpc.IsAlive() ) )
			EndWindup();
		if( threatPending && WallNow() - threatSince > 30.0 )
		{
			EndThreat();
			Notify( "No answer: time runs again" );
		}
		CiriReleaseTick();
		if( sneakOn )
			SneakTick();
		if( !IsCiri() && thePlayer.GetLevel() != lastLevel )
		{
			if( lastLevel > 0 && thePlayer.GetLevel() > lastLevel )
			{
				Notify( "Level up! Geralt is now level " + IntToString( thePlayer.GetLevel() ) + ". " + SkillPointsText() + " neuro_skills() lists what to learn" );
				SaveHint( "Level up" );
			}
			lastLevel = thePlayer.GetLevel();
		}
		if( sensesUntil > 0 && Now() > sensesUntil )
			SensesOff();
		inCombat = thePlayer.IsInCombat();
		if( !inCombat )
		{
			QuestTick();
			DurabilityTick();
			if( WallNow() - MaxF( lastSave, lastAutoSave ) > 180.0 )
				AutoSaveTick();
		}
		if( GetCurrentStateName() == 'NeuroProbe_Walk' )
			ScoutTick();
		if( sweepOn && inCombat )
			EndSweep( "a fight" );
		else if( sweepOn && GetCurrentStateName() == 'NeuroProbe_Idle' && Now() - sweepAt > 0.8 && !GetLootPopup() )
			SweepNext();
		if( inCombat != wasInCombat )
		{
			wasInCombat = inCombat;
			if( inCombat )
				EndSweep( "a fight" );
			// she already chose to fight, or this is the same fight flickering: no prompt
			if( inCombat && ( GetCurrentStateName() == 'NeuroProbe_Fight' || fightTarget || Now() - lastCombatEnd < 15.0 || !ThreatPrompt() ) )
				Notify( "Combat started. " + CombatStatus() );
			else if( !inCombat )
			{
				EndWindup();
				EndThreat();
				lastCombatEnd = Now();
				closeCallSaid = false;
				Notify( "Combat over. Geralt HP " + Pct( thePlayer.GetStatPercents( BCS_Vitality ) ) + AfterFightHint() );
			}
		}
	}

	public function IsFlyingActor( a : CActor ) : bool
	{
		var npc : CNewNPC;
		npc = (CNewNPC)a;
		return npc && npc.IsFlying();
	}

	public function HasCrossbow() : bool
	{
		var item : SItemUniqueId;
		var inv : CInventoryComponent;

		if( IsCiri() )
			return false;
		inv = thePlayer.GetInventory();
		return GetWitcherPlayer().GetItemEquippedOnSlot( EES_RangedWeapon, item ) && inv.IsIdValid( item );
	}

	// One quick-aimed bolt at the enemy, the same as tapping the crossbow key. Bolts knock
	// flying enemies (harpies, wyverns) out of the air. False if Geralt can't shoot now.
	public function ShootAt( enemy : CActor ) : bool
	{
		if( !HasCrossbow() || !thePlayer.IsActionAllowed( EIAB_Crossbow ) || thePlayer.IsCurrentlyUsingItemL() )
			return false;
		GetWitcherPlayer().SelectQuickslotItem( EES_RangedWeapon );
		AimAt( enemy );
		thePlayer.SetIsAimingCrossbow( true );
		thePlayer.SetupCombatAction( EBAT_ItemUse, BS_Pressed );
		thePlayer.SetupCombatAction( EBAT_ItemUse, BS_Released );
		thePlayer.SetIsAimingCrossbow( false );
		headingOverride = false;
		fightPauseUntil = Now() + 1.5;	// an attack in progress waits for the shot and reload
		return true;
	}

	public function Shoot( id : int )
	{
		var enemy : CActor;

		if( id >= 0 && id < known.Size() )
			enemy = (CActor)known[id];
		if( !enemy || !enemy.IsAlive() )
		{
			Notify( "shoot: no living target " + IntToString( id ) + ", run neuro_combat first" );
			return;
		}
		Acted();
		if( !HasCrossbow() )
			Notify( "shoot: Geralt has no crossbow equipped" );
		else if( !ShootAt( enemy ) )
			Notify( "shoot: can't use the crossbow right now" );
		else if( IsFlyingActor( enemy ) )
			Notify( "Shooting " + Label( enemy ) + " out of the air" );
		else
			Notify( "Shooting " + Label( enemy ) );
	}

	// ----------------------------------------------------------- bombs

	public function BombSlot( k : int ) : EEquipmentSlots
	{
		if( k == 2 )
			return EES_Petard2;
		return EES_Petard1;
	}

	// "samum" matches "Samum" and "dancing_star" matches "Dancing Star" (the bridge sends names
	// lowercased with spaces as underscores)
	public function BombMatches( item : SItemUniqueId, filter : string ) : bool
	{
		if( filter == "" )
			return true;
		return StrFindFirst( StrReplaceAll( StrLower( ItemName( item ) ), " ", "_" ), filter ) >= 0;
	}

	// The bomb slot to throw from: a charged bomb already in a bomb slot (matching the name if one
	// was given), else any charged bomb in the bags, put in bomb slot 1 first. False if none.
	public function ReadyBomb( filter : string, out slot : EEquipmentSlots, out item : SItemUniqueId ) : bool
	{
		var w : W3PlayerWitcher;
		var inv : CInventoryComponent;
		var all : array< SItemUniqueId >;
		var i, k : int;

		w = GetWitcherPlayer();
		if( !w )
			return false;
		inv = thePlayer.GetInventory();
		for( k = 1; k <= 2; k += 1 )
		{
			if( w.GetItemEquippedOnSlot( BombSlot( k ), item ) && inv.IsIdValid( item ) && inv.IsItemBomb( item )
				&& Charges( inv, item ) > 0 && BombMatches( item, filter ) )
			{
				slot = BombSlot( k );
				return true;
			}
		}
		inv.GetAllItems( all );
		for( i = 0; i < all.Size(); i += 1 )
		{
			if( inv.IsItemBomb( all[i] ) && Charges( inv, all[i] ) > 0 && BombMatches( all[i], filter )
				&& w.EquipItemInGivenSlot( all[i], EES_Petard1, false ) )
			{
				item = all[i];
				slot = EES_Petard1;
				return true;
			}
		}
		return false;
	}

	// "<br>Bombs (neuro_bomb(id)): Samum x3, Grapeshot (0: meditate to refill)", or "" with none slotted.
	public function BombsText() : string
	{
		var w : W3PlayerWitcher;
		var inv : CInventoryComponent;
		var item : SItemUniqueId;
		var k, n : int;
		var t : string;

		w = GetWitcherPlayer();
		if( !w || IsCiri() )
			return "";
		inv = thePlayer.GetInventory();
		for( k = 1; k <= 2; k += 1 )
		{
			if( !w.GetItemEquippedOnSlot( BombSlot( k ), item ) || !inv.IsIdValid( item ) || !inv.IsItemBomb( item ) )
				continue;
			n = Charges( inv, item );
			if( t != "" )
				t += ", ";
			if( n > 0 )
				t += ItemName( item ) + " x" + IntToString( n );
			else
				t += ItemName( item ) + " (0: meditate to refill)";
		}
		if( t == "" )
			return "";
		return "<br>Bombs (neuro_bomb(id)): " + t;
	}

	// One bomb at the enemy, the same as tapping the throw button with it locked on (like ShootAt).
	public function ThrowBomb( id : int, filter : string )
	{
		var enemy : CActor;
		var slot : EEquipmentSlots;
		var item : SItemUniqueId;
		var label : string;
		var left : int;

		if( id >= 0 && id < known.Size() )
			enemy = (CActor)known[id];
		if( !enemy || !enemy.IsAlive() )
		{
			Notify( "bomb: no living target " + IntToString( id ) + ", run neuro_combat first" );
			return;
		}
		Acted();
		if( Now() < fightPauseUntil )
		{
			Notify( "bomb: a sign, potion or shot is still playing, throw again in a moment" );
			return;
		}
		if( thePlayer.HasBuff( EET_Stagger ) || thePlayer.HasBuff( EET_LongStagger ) || thePlayer.HasBuff( EET_Knockdown ) || thePlayer.HasBuff( EET_HeavyKnockdown ) )
		{
			Notify( "bomb: Geralt is knocked off balance, throw again in a moment" );
			return;
		}
		if( !thePlayer.IsActionAllowed( EIAB_QuickSlots ) || thePlayer.IsCurrentlyUsingItemL() )
		{
			Notify( "bomb: Geralt can't throw right now" );
			return;
		}
		if( !ReadyBomb( filter, slot, item ) )
		{
			if( filter != "" )
				Notify( "bomb: no " + filter + " bomb with charges left (meditate to refill, or neuro_alchemy to brew)" );
			else
				Notify( "bomb: no bombs with charges left: brew some (neuro_alchemy), buy them, or meditate to refill" );
			return;
		}
		label = ItemName( item );
		left = Charges( thePlayer.GetInventory(), item ) - 1;
		GetWitcherPlayer().SelectQuickslotItem( slot );
		AimAt( enemy );
		thePlayer.SetupCombatAction( EBAT_ItemUse, BS_Pressed );
		thePlayer.SetupCombatAction( EBAT_ItemUse, BS_Released );
		headingOverride = false;
		fightPauseUntil = Now() + 1.2;	// an attack in progress waits for the throw
		Notify( "Threw " + label + " at " + Label( enemy ) + " (" + IntToString( left ) + " left)" );
	}

	// ----------------------------------------------------------- menus
	// Everything goes through the same game functions the menus use; neuro_show opens the page
	// so chat can see it, and an open page is refreshed after each change.

	public function ItemName( id : SItemUniqueId ) : string
	{
		var inv : CInventoryComponent;
		inv = thePlayer.GetInventory();
		return NPClean( GetLocStringByKeyExt( inv.GetItemLocalizedNameByUniqueID( id ) ) );
	}

	// Gear that competes for an equipment slot; "" for everything else.
	public function GearKind( id : SItemUniqueId ) : string
	{
		return GearKindIn( thePlayer.GetInventory(), id );
	}

	// Same, for an item in any inventory (a shop's too).
	public function GearKindIn( inv : CInventoryComponent, id : SItemUniqueId ) : string
	{
		if( inv.IsItemSteelSwordUsableByPlayer( id ) )	return "steel sword";
		if( inv.IsItemSilverSwordUsableByPlayer( id ) )	return "silver sword";
		if( inv.IsItemCrossbow( id ) )					return "crossbow";
		if( inv.IsItemChestArmor( id ) )				return "armor";
		if( inv.IsItemGloves( id ) )					return "gloves";
		if( inv.IsItemPants( id ) )						return "trousers";
		if( inv.IsItemBoots( id ) )						return "boots";
		return "";
	}

	public function GearStat( id : SItemUniqueId ) : float
	{
		return GearStatIn( thePlayer.GetInventory(), id );
	}

	public function GearStatIn( inv : CInventoryComponent, id : SItemUniqueId ) : float
	{
		var lbl : string;
		var v : float;

		inv.GetItemPrimaryStat( id, lbl, v );
		return v;
	}

	// " (steel sword, Damage 120, level 12) [BETTER than his best steel sword: 95]" for a shop item.
	public function GearCompare( inv : CInventoryComponent, id : SItemUniqueId ) : string
	{
		var kind, lbl, t : string;
		var v : float;
		var k, lvl : int;

		kind = GearKindIn( inv, id );
		if( kind == "" )
			return "";
		inv.GetItemPrimaryStat( id, lbl, v );
		lvl = inv.GetItemLevel( id );
		t = " (" + kind + ", ";
		if( lbl != "" )
			t += NPClean( lbl ) + " ";
		t += FloatToStringPrec( v, 0 ) + ", level " + IntToString( lvl );
		if( lvl > thePlayer.GetLevel() )
			t += ", too high for Geralt yet";
		t += ")";
		k = GearIndex( kind );
		if( k < 0 )
			t += " [Geralt has no " + kind + "]";
		else if( v > gearBest[k].bestStat )
			t += " [BETTER than his best " + kind + ": " + FloatToStringPrec( gearBest[k].bestStat, 0 ) + "]";
		else if( gearBest[k].hasWorn && v > gearBest[k].wornStat )
			t += " [better than what he wears (" + FloatToStringPrec( gearBest[k].wornStat, 0 ) + "), not his best]";
		else
			t += " [not better than his best: " + FloatToStringPrec( gearBest[k].bestStat, 0 ) + "]";
		return t;
	}

	public function GearIndex( kind : string ) : int
	{
		var k : int;

		for( k = 0; k < gearBest.Size(); k += 1 )
			if( gearBest[k].kind == kind )
				return k;
		return -1;
	}

	// One pass over the inventory: per gear kind the best item (ties: the first), the best one
	// Geralt's level allows, and what is worn. Call before anything that asks IsBestOfKind.
	public function RebuildBest()
	{
		var inv : CInventoryComponent;
		var all : array< SItemUniqueId >;
		var g : NPGearBest;
		var i, k : int;
		var kind : string;
		var v : float;

		inv = thePlayer.GetInventory();
		inv.GetAllItems( all );
		gearBest.Clear();
		for( i = 0; i < all.Size(); i += 1 )
		{
			kind = GearKind( all[i] );
			if( kind == "" )
				continue;
			v = GearStat( all[i] );
			k = GearIndex( kind );
			if( k < 0 )
			{
				g.kind = kind;
				g.best = all[i];
				g.bestStat = v;
				g.hasUsable = false;
				g.hasWorn = false;
				gearBest.PushBack( g );
				k = gearBest.Size() - 1;
			}
			g = gearBest[k];
			if( v > g.bestStat )
			{
				g.best = all[i];
				g.bestStat = v;
			}
			if( thePlayer.HasRequiredLevelToEquipItem( all[i] ) && ( !g.hasUsable || v > g.usableStat ) )
			{
				g.usable = all[i];
				g.usableStat = v;
				g.hasUsable = true;
			}
			if( GetWitcherPlayer().IsItemEquipped( all[i] ) )
			{
				g.wornStat = v;
				g.hasWorn = true;
			}
			gearBest[k] = g;
		}
	}

	public function IsBestOfKind( id : SItemUniqueId ) : bool
	{
		var k : int;

		if( gearBest.Size() == 0 )
			RebuildBest();
		k = GearIndex( GearKind( id ) );
		if( k < 0 )
			return false;
		return gearBest[k].best == id;
	}

	// Why an item must not be dropped or sold; "" if it may go.
	public function ProtectReason( id : SItemUniqueId ) : string
	{
		var inv : CInventoryComponent;

		inv = thePlayer.GetInventory();
		if( inv.IsItemQuest( id ) || inv.ItemHasTag( id, 'NoDrop' ) )
			return "quest item";
		if( inv.GetItemName( id ) == 'Crowns' )
			return "money";
		if( GetWitcherPlayer().IsItemEquipped( id ) )
			return "equipped";
		if( inv.IsItemArmorReapairKit( id ) || inv.IsItemWeaponReapairKit( id ) )
			return "repair kit";
		if( inv.IsItemSingletonItem( id ) )
			return "potions, bombs and oils refill when Geralt meditates";
		if( inv.IsItemSetItem( id ) )
			return "witcher gear set piece";
		if( GearKind( id ) != "" && inv.GetItemQuality( id ) >= 4 )
			return "relic or witcher quality";
		if( IsBestOfKind( id ) )
			return "best " + GearKind( id ) + " Geralt has";
		return "";
	}

	public function InvId( id : SItemUniqueId ) : int
	{
		var i : int;

		for( i = 0; i < invItems.Size(); i += 1 )
			if( invItems[i] == id )
				return i;
		invItems.PushBack( id );
		return invItems.Size() - 1;
	}

	public function InvItemById( n : int, out id : SItemUniqueId ) : bool
	{
		var inv : CInventoryComponent;

		inv = thePlayer.GetInventory();
		if( n < 0 || n >= invItems.Size() || !inv.IsIdValid( invItems[n] ) )
		{
			Notify( "No item " + IntToString( n ) + ": list them with neuro_inventory first" );
			return false;
		}
		id = invItems[n];
		return true;
	}

	public function CurrentMenu() : CR4MenuBase
	{
		var root : CR4MenuBase;

		root = (CR4MenuBase)theGame.GetGuiManager().GetRootMenu();
		if( !root )
			return NULL;
		return root.GetLastChild();
	}

	public function ShopMenu() : CR4InventoryMenu
	{
		var menu : CR4InventoryMenu;

		menu = (CR4InventoryMenu)CurrentMenu();
		if( menu && menu.NeuroIsShop() )
			return menu;
		return NULL;
	}

	// filter: gear (default), alchemy, ingredients, junk, all
	public function InventoryText( filter : string ) : string
	{
		var inv : CInventoryComponent;
		var all : array< SItemUniqueId >;
		var shop : CR4InventoryMenu;
		var i, shown, price : int;
		var kind, line, text, why : string;
		var keep : bool;

		inv = thePlayer.GetInventory();
		inv.GetAllItems( all );
		RebuildBest();
		shop = ShopMenu();
		for( i = 0; i < all.Size(); i += 1 )
		{
			if( inv.ItemHasTag( all[i], 'NoShow' ) )
				continue;
			kind = GearKind( all[i] );
			if( filter == "alchemy" )			keep = inv.IsItemAlchemyItem( all[i] );
			else if( filter == "ingredients" )	keep = inv.IsItemIngredient( all[i] );
			else if( filter == "junk" )			keep = inv.IsItemJunk( all[i] );
			else if( filter == "books" )		keep = inv.IsItemReadable( all[i] );
			else if( filter == "all" )			keep = true;
			else if( filter == "gear" )			keep = kind != "";
			else								keep = StrFindFirst( StrLower( ItemName( all[i] ) ), StrLower( filter ) ) >= 0;
			if( !keep )
				continue;
			line = "[" + IntToString( InvId( all[i] ) ) + "] " + ItemName( all[i] );
			if( inv.GetItemQuantity( all[i] ) > 1 )
				line += " x" + IntToString( inv.GetItemQuantity( all[i] ) );
			if( kind != "" )
				line += " (" + kind + ", " + FloatToStringPrec( GearStat( all[i] ), 0 ) + WornDelta( all[i], kind ) + ")";
			if( inv.IsItemReadable( all[i] ) && !FactsDoesExist( ReadFact( all[i] ) ) )
				line += " [unread: neuro_read(" + IntToString( InvId( all[i] ) ) + ")]";
			if( GetWitcherPlayer().IsItemEquipped( all[i] ) )
				line += " [EQUIPPED]";
			else if( kind != "" && !thePlayer.HasRequiredLevelToEquipItem( all[i] ) )
				line += " [needs level " + IntToString( inv.GetItemLevel( all[i] ) ) + "]";
			why = ProtectReason( all[i] );
			if( why != "" && why != "equipped" )
				line += " [keep: " + why + "]";
			if( shop && why == "" )
			{
				price = shop.NeuroSellPrice( all[i] );
				if( price > 0 )
					line += " sells for " + IntToString( price );
			}
			if( shown < 30 )
				text += line + "<br>";
			shown += 1;
		}
		if( shown > 30 )
			text += "(+" + IntToString( shown - 30 ) + " more)";
		if( shown == 0 )
			text = "Nothing here<br>";
		return "Inventory (" + filter + "), " + IntToString( thePlayer.GetMoney() ) + " crowns, " + WeightText() + ":<br>" + text + BetterGearText() + WeightWarning() + DurabilityWarning();
	}

	// ", +18 vs worn" for gear not worn (RebuildBest first); "" for what's worn or stat-less gear.
	public function WornDelta( id : SItemUniqueId, kind : string ) : string
	{
		var k : int;
		var d : float;

		if( GetWitcherPlayer().IsItemEquipped( id ) )
			return "";
		k = GearIndex( kind );
		if( k < 0 || !gearBest[k].hasWorn )
			return ", nothing worn";
		if( GearStat( id ) == 0 && gearBest[k].wornStat == 0 )
			return "";
		d = GearStat( id ) - gearBest[k].wornStat;
		if( AbsF( d ) < 0.5 )
			return ", same as worn";
		if( d > 0 )
			return ", +" + FloatToStringPrec( d, 0 ) + " vs worn";
		return ", " + FloatToStringPrec( d, 0 ) + " vs worn";
	}

	// Gear Geralt can wear now that beats what's worn in the same slot.
	public function BetterGearText() : string
	{
		var g : NPGearBest;
		var k : int;
		var text : string;

		if( IsCiri() )
			return "";
		RebuildBest();
		for( k = 0; k < gearBest.Size(); k += 1 )
		{
			g = gearBest[k];
			if( g.hasUsable && !GetWitcherPlayer().IsItemEquipped( g.usable ) && ( !g.hasWorn || g.usableStat > g.wornStat ) )
				text += "<br>Better " + g.kind + ": [" + IntToString( InvId( g.usable ) ) + "] " + ItemName( g.usable ) + ", neuro_equip(" + IntToString( InvId( g.usable ) ) + ")";
		}
		return text + MutagenHint();
	}

	// The keep-rules guard against losing items for good: check them against a brute-force
	// answer. Every equipped, quest and repair item and every unique top item must be kept.
	public function SelfTest()
	{
		var inv : CInventoryComponent;
		var all : array< SItemUniqueId >;
		var i, j, checked : int;
		var must, higher, tie : bool;
		var kind, fails : string;
		var v : float;

		inv = thePlayer.GetInventory();
		inv.GetAllItems( all );
		RebuildBest();
		for( i = 0; i < all.Size(); i += 1 )
		{
			if( inv.ItemHasTag( all[i], 'NoShow' ) )
				continue;
			must = GetWitcherPlayer().IsItemEquipped( all[i] ) || inv.IsItemQuest( all[i] ) || inv.IsItemArmorReapairKit( all[i] ) || inv.IsItemWeaponReapairKit( all[i] );
			kind = GearKind( all[i] );
			if( kind != "" )
			{
				v = GearStat( all[i] );
				higher = false;
				tie = false;
				for( j = 0; j < all.Size(); j += 1 )
				{
					if( j == i || GearKind( all[j] ) != kind )
						continue;
					if( GearStat( all[j] ) > v )
						higher = true;
					else if( GearStat( all[j] ) == v )
						tie = true;
				}
				if( !higher && !tie )
					must = true;
			}
			if( must )
			{
				checked += 1;
				if( ProtectReason( all[i] ) == "" )
					fails += " " + ItemName( all[i] ) + ";";
			}
		}
		if( fails == "" )
			Notify( "Selftest passed: all " + IntToString( checked ) + " must-keep items are protected" );
		else
			Notify( "SELFTEST FAILED, these could be sold or dropped:" + fails );
		Notify( NPGwentSelfTest() );
	}

	public function Equip( n : int )
	{
		var id : SItemUniqueId;
		var menu : CR4InventoryMenu;
		var kind, lbl, delta : string;
		var k : int;
		var before, v, d : float;
		var hadWorn : bool;

		if( !InvItemById( n, id ) )
			return;
		// what the slot had before, for "+18 Damage over the previous one" (gear only)
		kind = GearKind( id );
		if( kind != "" )
		{
			RebuildBest();
			k = GearIndex( kind );
			hadWorn = k >= 0 && gearBest[k].hasWorn;
			if( hadWorn )
				before = gearBest[k].wornStat;
		}
		if( !thePlayer.HasRequiredLevelToEquipItem( id ) )
			Notify( "Geralt's level is too low for " + ItemName( id ) );
		else if( GetWitcherPlayer().IsItemEquipped( id ) )
			Notify( ItemName( id ) + " is already equipped" );
		else if( GetWitcherPlayer().EquipItem( id ) )
		{
			menu = (CR4InventoryMenu)CurrentMenu();
			if( menu )
				menu.UpdateData();
			if( hadWorn )
			{
				thePlayer.GetInventory().GetItemPrimaryStat( id, lbl, v );
				d = v - before;
				if( v != 0 || before != 0 )
				{
					if( AbsF( d ) < 0.5 )
						delta = " (same " + NPClean( lbl ) + " as the previous one)";
					else if( d > 0 )
						delta = " (+" + FloatToStringPrec( d, 0 ) + " " + NPClean( lbl ) + " over the previous one)";
					else
						delta = " (" + FloatToStringPrec( d, 0 ) + " " + NPClean( lbl ) + " below the previous one)";
				}
			}
			Notify( "Equipped " + ItemName( id ) + delta );
		}
		else
			Notify( "Couldn't equip " + ItemName( id ) + " right now" );
	}

	// Needs the inventory page open (chat sees what goes); opens it if needed.
	public function Drop( n : int, qty : int )
	{
		var id : SItemUniqueId;
		var menu : CR4InventoryMenu;
		var why : string;
		var q : int;

		if( !InvItemById( n, id ) )
			return;
		RebuildBest();
		why = ProtectReason( id );
		if( why != "" )
		{
			Notify( "Won't drop " + ItemName( id ) + ": " + why );
			return;
		}
		menu = (CR4InventoryMenu)CurrentMenu();
		if( menu && menu.NeuroIsShop() )
		{
			Notify( "This is a shop: sell it instead, neuro_sell(" + IntToString( n ) + ")" );
			return;
		}
		if( !menu )
		{
			ShowMenu( 'inventory' );
			Notify( "Opened the inventory: drop it again now" );
			return;
		}
		q = qty;
		if( q <= 0 )
			q = 1;
		if( q > thePlayer.GetInventory().GetItemQuantity( id ) )
			q = thePlayer.GetInventory().GetItemQuantity( id );
		Notify( "Dropping " + ItemName( id ) + " x" + IntToString( q ) );
		menu.DropItem( id, q );
		menu.UpdateData();
	}

	// Only while a merchant's shop page is open.
	public function Sell( n : int, qty : int )
	{
		var id, sold : SItemUniqueId;
		var shop : CR4InventoryMenu;
		var why, label : string;
		var q, price : int;

		if( !InvItemById( n, id ) )
			return;
		shop = ShopMenu();
		if( !shop )
		{
			Notify( "sell: open a shop first (talk to a merchant, choose [Shop])" );
			return;
		}
		RebuildBest();
		why = ProtectReason( id );
		if( why != "" )
		{
			Notify( "Won't sell " + ItemName( id ) + ": " + why );
			return;
		}
		price = shop.NeuroSellPrice( id );
		if( price <= 0 )
		{
			Notify( "The merchant won't buy " + ItemName( id ) );
			return;
		}
		q = qty;
		if( q <= 0 )
			q = 1;
		if( q > thePlayer.GetInventory().GetItemQuantity( id ) )
			q = thePlayer.GetInventory().GetItemQuantity( id );
		if( shop.NeuroShopMoney() < price * q )
		{
			Notify( "The merchant only has " + IntToString( shop.NeuroShopMoney() ) + " crowns" );
			return;
		}
		label = ItemName( id );
		sold = shop.SellItem( id, q );
		shop.UpdateData();
		if( sold == GetInvalidUniqueId() )
			Notify( "The merchant refused " + label );
		else
			Notify( "Sold " + label + " x" + IntToString( q ) + " for " + IntToString( price * q ) + " crowns. Geralt has " + IntToString( thePlayer.GetMoney() ) );
	}

	// ----------------------------------------------------------- buying

	public function ShopId( id : SItemUniqueId ) : int
	{
		var i : int;

		for( i = 0; i < shopItems.Size(); i += 1 )
			if( shopItems[i] == id )
				return i;
		shopItems.PushBack( id );
		return shopItems.Size() - 1;
	}

	public function ShopItemName( comp : CInventoryComponent, id : SItemUniqueId ) : string
	{
		return NPClean( GetLocStringByKeyExt( comp.GetItemLocalizedNameByUniqueID( id ) ) );
	}

	// What's for sale, affordable first (dearest first within each), filtered by name or category.
	public function ShopText( filter : string ) : string
	{
		var shop : CR4InventoryMenu;
		var comp : CInventoryComponent;
		var items : array< SItemUniqueId >;
		var lines : array< string >;
		var scores : array< float >;
		var i, price, money, q, tooDear : int;
		var nm, line, want : string;
		var showAll : bool;

		shop = ShopMenu();
		if( !shop )
			return "shop: open a shop first (talk to a merchant, choose [Shop])";
		comp = shop.NeuroShopInv();
		ShopListFor( comp );
		RebuildBest();
		items = shop.NeuroShopItems();
		money = thePlayer.GetMoney();
		want = StrLower( filter );
		showAll = want == "all";
		if( showAll )
			want = "";
		for( i = 0; i < items.Size(); i += 1 )
		{
			nm = ShopItemName( comp, items[i] );
			if( want != "" && StrFindFirst( StrLower( nm ), want ) < 0 && StrFindFirst( StrLower( NameToString( comp.GetItemCategory( items[i] ) ) ), want ) < 0 )
				continue;
			price = comp.GetItemPriceModified( items[i], false );
			line = "[s" + IntToString( ShopId( items[i] ) ) + "] " + nm + " " + IntToString( price ) + " crowns" + GearCompare( comp, items[i] );
			if( comp.IsItemArmorReapairKit( items[i] ) )
				line += " [armor repair kit]";
			else if( comp.IsItemWeaponReapairKit( items[i] ) )
				line += " [weapon repair kit]";
			else if( comp.IsItemFood( items[i] ) )
				line += " [food: heals]";
			q = comp.GetItemQuantity( items[i] );
			if( q > 1 )
				line += " (" + IntToString( q ) + " in stock)";
			if( comp.ItemHasTag( items[i], 'Quest' ) )
				line += " [Quest]";
			if( price > money && !showAll )
			{
				tooDear += 1;		// can't buy it now: counted, not listed
				continue;
			}
			if( price > money )
			{
				line += " [can't afford]";
				scores.PushBack( (float)price - 1000000.0 );
			}
			else
				scores.PushBack( (float)price );
			lines.PushBack( line );
		}
		if( tooDear > 0 )
			lines.PushBack( "(" + IntToString( tooDear ) + " more Geralt can't afford: neuro_shop(all) lists them)" );
		if( tooDear > 0 )
			scores.PushBack( -2000000.0 );
		return "Shop (neuro_buy(s, qty)); Geralt has " + IntToString( money ) + " crowns:<br>" + SortedText( lines, scores, "Nothing for sale here", "shop" ) + StockUpHint();
	}

	// Item IDs belong to one merchant's inventory: a new merchant starts a fresh list.
	public function ShopListFor( comp : CInventoryComponent )
	{
		if( comp != shopComp )
		{
			shopItems.Clear();
			shopComp = comp;
		}
	}

	// ----------------------------------------------------------- essentials, stocking up

	public function IsEssential( inv : CInventoryComponent, id : SItemUniqueId, kind : string ) : bool
	{
		if( kind == "armorkit" )
			return inv.IsItemArmorReapairKit( id );
		if( kind == "weaponkit" )
			return inv.IsItemWeaponReapairKit( id );
		if( kind == "food" )
			return inv.IsItemFood( id );
		if( kind == "alcohol" )
			return inv.GetItemName( id ) == 'Alcohest' || inv.GetItemName( id ) == 'Dwarven spirit';
		return false;
	}

	public function CountEssential( kind : string ) : int
	{
		var inv : CInventoryComponent;
		var all : array< SItemUniqueId >;
		var i, n : int;

		inv = thePlayer.GetInventory();
		inv.GetAllItems( all );
		for( i = 0; i < all.Size(); i += 1 )
		{
			if( IsEssential( inv, all[i], kind ) )
				n += inv.GetItemQuantity( all[i] );
		}
		return n;
	}

	// "- armor repair kit: Geralt has 0; [s4] Armorer's tools 45 crowns" when he's short and the shop has one.
	public function StockLine( shop : CR4InventoryMenu, comp : CInventoryComponent, kind : string, want : int, label : string ) : string
	{
		var items : array< SItemUniqueId >;
		var i, have, price, bestPrice, best : int;

		have = CountEssential( kind );
		if( have >= want )
			return "";
		items = shop.NeuroShopItems();
		best = -1;
		bestPrice = 1000000;
		for( i = 0; i < items.Size(); i += 1 )
		{
			if( !IsEssential( comp, items[i], kind ) )
				continue;
			price = comp.GetItemPriceModified( items[i], false );
			if( price < bestPrice )
			{
				best = i;
				bestPrice = price;
			}
		}
		if( best < 0 )
			return "";
		return "<br>- " + label + ": Geralt has " + IntToString( have ) + "; [s" + IntToString( ShopId( items[best] ) ) + "] " + ShopItemName( comp, items[best] ) + " " + IntToString( bestPrice ) + " crowns";
	}

	public function StockUpHint() : string
	{
		var shop : CR4InventoryMenu;
		var comp : CInventoryComponent;
		var inv : CInventoryComponent;
		var all : array< SItemUniqueId >;
		var i : int;
		var text : string;
		var alchemy : bool;

		shop = ShopMenu();
		if( !shop )
			return "";
		comp = shop.NeuroShopInv();
		ShopListFor( comp );
		text = StockLine( shop, comp, "armorkit", 1, "armor repair kit" );
		text += StockLine( shop, comp, "weaponkit", 1, "weapon repair kit" );
		text += StockLine( shop, comp, "food", 5, "food or drink (heals out of combat)" );
		// strong alcohol refills potions and bombs when he meditates: only matters if he has some
		inv = thePlayer.GetInventory();
		inv.GetAllItems( all );
		for( i = 0; i < all.Size() && !alchemy; i += 1 )
			alchemy = inv.IsItemAlchemyItem( all[i] );
		if( alchemy )
			text += StockLine( shop, comp, "alcohol", 1, "strong alcohol (refills potions and bombs when meditating)" );
		if( text == "" )
			return "";
		return "<br>Low on essentials and this shop has them, might be a good idea to stock up (neuro_buy(s, qty)):" + text;
	}

	// From the inventory menu hook: a merchant's shop just opened.
	public function OnShopOpened()
	{
		Notify( "Shop open: neuro_shop() lists what's for sale with stats, neuro_buy(s, qty) buys, neuro_inventory() shows what Geralt could sell" + StockUpHint() + DurabilityWarning() );
	}

	// ----------------------------------------------------------- durability, repair kits

	// The first repair kit in Geralt's bags of the type that fits this item, if any.
	public function KitFor( id : SItemUniqueId, out kit : SItemUniqueId ) : bool
	{
		var inv : CInventoryComponent;
		var all : array< SItemUniqueId >;
		var i : int;
		var armor : bool;

		inv = thePlayer.GetInventory();
		armor = inv.IsItemAnyArmor( id );
		inv.GetAllItems( all );
		for( i = 0; i < all.Size(); i += 1 )
		{
			if( ( armor && inv.IsItemArmorReapairKit( all[i] ) ) || ( !armor && inv.IsItemWeaponReapairKit( all[i] ) ) )
			{
				kit = all[i];
				return true;
			}
		}
		return false;
	}

	// Worn gear at 40% or less: what fixes it.
	public function DurabilityWarning() : string
	{
		var inv : CInventoryComponent;
		var all : array< SItemUniqueId >;
		var kit : SItemUniqueId;
		var i : int;
		var r : float;
		var text : string;
		var hasKit : bool;

		inv = thePlayer.GetInventory();
		inv.GetAllItems( all );
		for( i = 0; i < all.Size(); i += 1 )
		{
			if( GearKind( all[i] ) == "" || !GetWitcherPlayer().IsItemEquipped( all[i] ) )
				continue;
			r = inv.GetItemDurabilityRatio( all[i] );
			if( r < 0 || r > 0.4 )
				continue;
			text += "<br>" + ItemName( all[i] ) + " is worn down to " + Pct( r ) + " (worn gear deals less damage / protects less)";
			hasKit = KitFor( all[i], kit );
			if( hasKit )
				text += ": neuro_repair(" + IntToString( InvId( all[i] ) ) + ") fixes it with " + ItemName( kit );
			else
				text += ": no repair kit for it, buy one from a blacksmith or armorer (or pay a smith to repair it)";
		}
		return text;
	}

	// Out of combat every 2 min: warn about worn gear, once until it changes.
	public function DurabilityTick()
	{
		var text : string;

		if( IsCiri() || Now() - lastDurCheck < 120.0 )
			return;
		lastDurCheck = Now();
		text = DurabilityWarning();
		if( text != "" && text != lastDurWarn )
			Notify( "Gear wearing out:" + text );
		lastDurWarn = text;
	}

	// Use a fitting repair kit on item n (from neuro_inventory).
	public function Repair( n : int )
	{
		var inv : CInventoryComponent;
		var all : array< SItemUniqueId >;
		var id : SItemUniqueId;
		var i : int;
		var r : float;
		var kitName, label : string;
		var done : bool;

		if( !InvItemById( n, id ) )
			return;
		inv = thePlayer.GetInventory();
		label = ItemName( id );
		r = inv.GetItemDurabilityRatio( id );
		if( r < 0 )
		{
			Notify( label + " doesn't wear out" );
			return;
		}
		if( r >= 0.99 )
		{
			Notify( label + " is already in full repair" );
			return;
		}
		if( thePlayer.IsInCombat() )
		{
			Notify( "Can't repair during a fight" );
			return;
		}
		// the game checks the kit fits (armor / steel / silver); try each kit Geralt carries
		inv.GetAllItems( all );
		for( i = 0; i < all.Size() && !done; i += 1 )
		{
			if( !inv.IsItemArmorReapairKit( all[i] ) && !inv.IsItemWeaponReapairKit( all[i] ) )
				continue;
			kitName = ItemName( all[i] );
			done = thePlayer.RepairItemUsingConsumable( id, all[i] );
		}
		if( done )
		{
			lastDurWarn = "";
			Notify( "Repaired " + label + " with " + kitName + ": now " + Pct( inv.GetItemDurabilityRatio( id ) ) );
		}
		else
			Notify( "No repair kit that fits " + label + ": buy one from a blacksmith (weapons) or armorer (armor), or pay a smith" );
	}

	public function Buy( n : int, qty : int )
	{
		var shop : CR4InventoryMenu;
		var comp : CInventoryComponent;
		var id : SItemUniqueId;
		var q, price, cost : int;
		var label : string;
		var ok : bool;

		shop = ShopMenu();
		if( !shop )
		{
			Notify( "buy: open a shop first (talk to a merchant, choose [Shop])" );
			return;
		}
		comp = shop.NeuroShopInv();
		if( comp != shopComp || n < 0 || n >= shopItems.Size() || !comp.IsIdValid( shopItems[n] ) )
		{
			Notify( "buy: no item s" + IntToString( n ) + " in this shop, neuro_shop() lists what's for sale" );
			return;
		}
		id = shopItems[n];
		label = ShopItemName( comp, id );
		q = qty;
		if( q <= 0 )
			q = 1;
		if( q > comp.GetItemQuantity( id ) )
			q = comp.GetItemQuantity( id );
		price = comp.GetItemPriceModified( id, false );
		cost = price * q;
		if( cost > thePlayer.GetMoney() )
		{
			Notify( "Geralt can't afford " + label + " x" + IntToString( q ) + ": " + IntToString( cost ) + " crowns, he has " + IntToString( thePlayer.GetMoney() ) );
			return;
		}
		ok = shop.BuyItem( id, q );
		if( ok )
			Notify( "Bought " + label + " x" + IntToString( q ) + " for " + IntToString( cost ) + " crowns. Geralt has " + IntToString( thePlayer.GetMoney() ) + " left" );
		else
			Notify( "The merchant wouldn't sell " + label );
	}

	// ----------------------------------------------------------- talk by name

	// Nearest loaded person whose name contains text (people farther than ~100 m aren't loaded).
	public function NpcNamed( text : string, range : float ) : CNewNPC
	{
		var actors : array< CActor >;
		var npc, best : CNewNPC;
		var i : int;
		var d, bestD : float;

		actors = GetActorsInRange( thePlayer, range, 300, '', true );
		bestD = 100000.0;
		for( i = 0; i < actors.Size(); i += 1 )
		{
			npc = (CNewNPC)actors[i];
			if( !npc || StrFindFirst( StrLower( npc.GetDisplayName() ), StrLower( text ) ) < 0 )
				continue;
			d = VecDistance( thePlayer.GetWorldPosition(), npc.GetWorldPosition() );
			if( d < bestD )
			{
				bestD = d;
				best = npc;
			}
		}
		return best;
	}

	// The map's own names for people-with-a-trade markers ("" for other markers).
	public function RoleLabel( t : name ) : string
	{
		var s : string;

		switch( t )
		{
			case 'Shopkeeper':
			case 'Blacksmith':
			case 'Armorer':
			case 'Hairdresser':
				s = GetLocStringByKeyExt( StrLower( "map_location_" + NameToString( t ) ) );
				break;
			case 'Alchemic':
				s = GetLocStringByKeyExt( "map_location_alchemic" );
				break;
			case 'Herbalist':
				s = GetLocStringByKeyExt( "herbalist" );
				break;
			case 'Innkeeper':
				s = GetLocStringById( 175619 );
				break;
			case 'Enchanter':
				s = GetLocStringByKeyExt( "panel_map_enchanter_pin_name" );
				break;
			default:
				return "";
		}
		if( s == "" )
			s = NameToString( t );
		return NPClean( s );
	}

	// Nearest known map marker for a trade ("blacksmith", "innkeeper", "merchant"...).
	public function RolePin( text : string, out pos : Vector, out label : string ) : bool
	{
		var mgr : CCommonMapManager;
		var pins : array< SCommonMapPinInstance >;
		var me : Vector;
		var i : int;
		var d, bestD : float;
		var nm, want : string;
		var found, hit : bool;

		mgr = theGame.GetCommonMapManager();
		pins = mgr.GetMapPinInstances( theGame.GetWorld().GetDepotPath() );
		me = thePlayer.GetWorldPosition();
		want = StrLower( text );
		bestD = 100000.0;
		for( i = 0; i < pins.Size(); i += 1 )
		{
			if( pins[i].isDisabled || !( pins[i].isKnown || pins[i].isDiscovered ) )
				continue;
			nm = RoleLabel( pins[i].type );
			if( nm == "" )
				continue;
			hit = StrFindFirst( StrLower( nm ), want ) >= 0 || StrFindFirst( StrLower( NameToString( pins[i].type ) ), want ) >= 0;
			if( !hit && pins[i].type == 'Shopkeeper' && ( want == "merchant" || want == "trader" ) )
				hit = true;
			if( !hit )
				continue;
			d = VecDistance2D( me, pins[i].position );
			if( d < bestD )
			{
				bestD = d;
				pos = pins[i].position;
				label = nm;
				found = true;
			}
		}
		return found;
	}

	public function TalkByName( text : string )
	{
		var npc : CNewNPC;
		var pos : Vector;
		var label : string;
		var found : bool;

		npc = NpcNamed( text, 300.0 );
		if( npc )
		{
			TalkTo( IdOf( npc ) );
			return;
		}
		found = RolePin( text, pos, label );
		if( !found )
		{
			Notify( "talk_name: nobody called " + text + " nearby. People farther than about 100 m aren't loaded, so walk closer first; trades (blacksmith, innkeeper, merchant...) can be found from the map" );
			return;
		}
		StartPathWalk( pos, 5.0, "the " + label );
		talkName = text;		// after StartPathWalk: it clears pending talks
		Notify( "Nobody called " + text + " is close enough to see. Walking to the nearest " + label + " on the map (" + DirText( pos ) + "), then talking to them" );
	}


	// ----------------------------------------------------------- death, saving

	// What the death screen's "continue" does: reload at the last checkpoint.
	public function ContinueAfterDeath()
	{
		theGame.SetIsRespawningInLastCheckpoint();
		theGame.LoadLastGameInit( true );
	}

	public function SaveNow()
	{
		if( theGame.AreSavesLocked() )
		{
			Notify( "Can't save right now (a fight, a scene or the story blocks saving here)" );
			return;
		}
		theGame.SaveGame( SGT_QuickSave, -1 );
		lastSave = WallNow();
		Notify( "Game saved (quick save)" );
	}

	// Every 3 min, a quick save while nothing is going on (no fight, scene, menu, swim or damage over
	// time, HP over 30 %): a death then costs minutes, not the session (the first LLM session lost its
	// loot and gear to bees). Quiet: only the script log hears about it.
	public function AutoSaveTick()
	{
		if( threatPending || !thePlayer.IsAlive() || theGame.IsDialogOrCutscenePlaying() || CurrentMenu() || GetLootPopup()
			|| thePlayer.IsSwimming() || thePlayer.IsDiving() || thePlayer.GetStatPercents( BCS_Vitality ) < 0.3
			|| PassiveHurt() != "" || theGame.AreSavesLocked() )
			return;
		theGame.SaveGame( SGT_QuickSave, -1 );
		lastAutoSave = WallNow();
		NPLog( "autosave", "quick save" );
	}

	// ------------------------------------------------------------- message boxes
	// The game's yes/no and ok/cancel boxes (the Gwent tutorial question, confirmations...): until
	// someone answers, nothing else can happen. Neuro gets the text and options and picks one.

	public function MessageBox() : W3MessagePopupData
	{
		var popup : CR4MessagePopup;
		var d : W3MessagePopupData;

		popup = (CR4MessagePopup)theGame.GetGuiManager().GetPopup( 'MessagePopup' );
		if( !popup )
			return NULL;
		d = popup.GetCurrentMessageData();
		if( !d || d.actionsList.Size() == 0 )
			return NULL;		// a progress box (saving...) has nothing to answer
		return d;
	}

	// The open box's id for the state line, "none" without one.
	public function PopupState() : string
	{
		var d : W3MessagePopupData;

		d = MessageBox();
		if( !d )
			return "none";
		return IntToString( d.messageId );
	}

	public function MessageBoxText( d : W3MessagePopupData ) : string
	{
		var title, msg, t : string;
		var i : int;

		title = d.titleText;
		msg = d.messageText;
		if( d.autoLocalize )
		{
			title = GetLocStringByKeyExt( title );
			msg = GetLocStringByKeyExt( msg );
		}
		t = "Message box";
		if( NPClean( StripTags( title ) ) != "" )
			t += " '" + NPClean( StripTags( title ) ) + "'";
		t += ": " + NPClean( StripTags( msg ) ) + "<br>Answer with neuro_popup_choose(n):";
		for( i = 0; i < d.actionsList.Size(); i += 1 )
			t += " [" + IntToString( i ) + "] " + NPClean( d.actionsList[i].label );
		return t;
	}

	// From MenuTick: tell her once per box.
	public function PopupTick()
	{
		var d : W3MessagePopupData;

		d = MessageBox();
		if( !d )
		{
			popupShown = false;
			return;
		}
		if( popupShown && d.messageId == popupTold )
			return;
		popupShown = true;
		popupTold = d.messageId;
		Notify( MessageBoxText( d ), true );
	}

	// Same as clicking the button: the game's own callback, then the box goes away.
	public function PopupChoose( n : int )
	{
		var d : W3MessagePopupData;
		var gm : CR4GuiManager;
		var label : string;

		d = MessageBox();
		if( !d )
		{
			Notify( "popup_choose: no message box is open" );
			return;
		}
		if( n < 0 || n >= d.actionsList.Size() )
		{
			Notify( "popup_choose: no option " + IntToString( n ) + " (0 to " + IntToString( d.actionsList.Size() - 1 ) + ")" );
			return;
		}
		label = NPClean( d.actionsList[n].label );
		gm = theGame.GetGuiManager();
		gm.UserDialogCallback( d.messageId, d.actionsList[n].actionId );
		gm.HideUserDialog( d.messageId );
		popupShown = false;
		Notify( "Answered the message box: " + label );
	}

	// ------------------------------------------------------------- deaths per place

	// Any death within 40 m of the last one and within 15 min counts towards the same place.
	public function CountPlaceDeath()
	{
		var me : Vector;

		me = thePlayer.GetWorldPosition();
		if( placeDeaths > 0 && WallNow() - deathAt < 900.0 && VecDistance2D( me, deathPos ) < 40.0 )
			placeDeaths += 1;
		else
			placeDeaths = 1;
		deathPos = me;
		deathAt = WallNow();
	}

	public function PlaceDeathText() : string
	{
		var t : string;

		if( placeDeaths < 2 )
			return "";
		if( placeDeaths == 2 )
			t = " Second death at this spot in a few minutes: something here (water, a drop, a hazard or a pack of enemies) keeps killing Geralt. Come at it another way, or leave it for now.";
		else
			t = " Death " + IntToString( placeDeaths ) + " at this spot: leave it for now (another quest, neuro_quests). If the checkpoint itself is the trap, neuro_load_older() loads the save before the last one.";
		if( !IsCiri() && HealSlot() == 0 )
			t += " No healing potion is ready: brew or buy Swallow, or meditate to refill it, before trying again.";
		return t;
	}

	// The save before the newest one (the newest is usually the checkpoint that keeps killing him).
	public function LoadOlder()
	{
		var saves : array< SSavegameInfo >;
		var root : CR4MenuBase;

		theGame.ListSavedGames( saves );
		if( saves.Size() < 2 )
		{
			Notify( "load_older: there's no older save to load" );
			return;
		}
		// shortcut: takes the list as newest first, the order the game's load menu shows; if a
		// much older save loads, sort by the display name's date instead
		root = (CR4MenuBase)theGame.GetGuiManager().GetRootMenu();
		Notify( "Loading the save before the last one: " + NPClean( theGame.GetDisplayNameForSavedGame( saves[1] ) ) );
		placeDeaths = 0;
		theGame.LoadGameInit( saves[1], root && root.GetMenuName() == 'DeathScreenMenu' );
	}

	// ------------------------------------------------------------- hard hitters

	// From the damage hook: one blow took pct (0..1) of Geralt's health. Warned once per enemy.
	public function HardHit( a : CActor, pct : float )
	{
		if( !a || a == thePlayer || hardHitters.Contains( a ) )
			return;
		hardHitters.PushBack( a );
		Notify( "WARNING: " + Label( a ) + " took " + Pct( pct ) + " of Geralt's health in one blow: don't trade blows with it. Quen absorbs one hit, dodge its wind-ups, keep distance with the crossbow or bombs, or retreat.", false, 'hardhit' );
	}

	// ------------------------------------------------------------- stalled objective

	// From QuestTick (only when idle, every 150 s at most): the same objective for 15 min.
	public function StuckTick()
	{
		var obj : string;

		obj = ObjectiveText();
		if( obj != objText )
		{
			objText = obj;
			objSince = WallNow();
			return;
		}
		if( WallNow() - objSince < 900.0 || WallNow() - lastStuckHint < 900.0 )
			return;
		lastStuckHint = WallNow();
		Notify( "Still on '" + obj + "' after 15 minutes. What usually moves a quest on: Witcher Senses near the objective (neuro_senses, then neuro_investigate or neuro_follow_trail), talking to the people there, neuro_follow_quest again, or another quest for now (neuro_quests, neuro_track)." );
	}

	// After a quest update or a level up: suggest saving, at most every 10 min.
	public function SaveHint( why : string )
	{
		if( WallNow() - MaxF( lastSave, lastSaveHint ) < 600.0 )
			return;
		lastSaveHint = WallNow();
		Notify( why + ": a good moment to save, neuro_save()" );
	}

	// ----------------------------------------------------------- notice boards

	public function NearestBoard( range : float ) : W3NoticeBoard
	{
		var ents : array< CGameplayEntity >;
		var b, best : W3NoticeBoard;
		var i : int;
		var d, bestD : float;

		FindGameplayEntitiesInRange( ents, thePlayer, range, 20, '', 0, NULL, 'W3NoticeBoard' );
		bestD = 100000.0;
		for( i = 0; i < ents.Size(); i += 1 )
		{
			b = (W3NoticeBoard)ents[i];
			if( !b )
				continue;
			d = VecDistance( thePlayer.GetWorldPosition(), b.GetWorldPosition() );
			if( d < bestD )
			{
				bestD = d;
				best = b;
			}
		}
		return best;
	}

	// Walk to the nearest board (if needed) and open it the way the game does.
	public function OpenBoard()
	{
		var b : W3NoticeBoard;

		b = NearestBoard( 60.0 );
		if( !b )
		{
			Notify( "No notice board within 60 m: neuro_places lists them (Notice board)" );
			return;
		}
		if( VecDistance2D( thePlayer.GetWorldPosition(), b.GetWorldPosition() ) > 3.0 )
		{
			StartPathWalk( b.GetWorldPosition(), 2.5, "the notice board" );
			boardTarget = b;	// after StartPathWalk: it clears targets
			return;
		}
		ShowBoard( b );
	}

	// Opening the panel marks the board visited and sets the facts quests check for.
	public function ShowBoard( b : W3NoticeBoard )
	{
		var errands : array< ErrandDetailsList >;
		var i, n : int;
		var text, title, body : string;

		boardTarget = NULL;
		b.OpenNoticeboardPanel();
		errands = b.activeErrands;
		for( i = 0; i < errands.Size() && n < 6; i += 1 )
		{
			if( errands[i].errandStringKey == "" )
				continue;
			n += 1;
			title = NPClean( StripTags( GetLocStringByKeyExt( errands[i].errandStringKey ) ) );
			body = NPClean( StripTags( GetLocStringByKeyExt( errands[i].errandStringKey + "_text" ) ) );
			text += "<br>[" + IntToString( i ) + "] " + title;
			if( errands[i].newQuestFact == "flaw" || errands[i].displayAsFluff )
				text += " (just a notice)";
			text += ": " + body;
		}
		if( text == "" )
			Notify( "The notice board is empty. neuro_close_menu() leaves it" );
		else
			Notify( "Notice board (neuro_take_notice(n) takes one, neuro_close_menu() leaves):" + text );
	}

	public function TakeNotice( n : int )
	{
		var menu : CR4NoticeBoardMenu;
		var b : W3NoticeBoard;
		var errands : array< ErrandDetailsList >;
		var key, title : string;

		menu = (CR4NoticeBoardMenu)theGame.GetGuiManager().GetRootMenu();
		if( menu )
			b = menu.board;
		if( !b )
		{
			Notify( "Open a notice board first: neuro_board()" );
			return;
		}
		errands = b.activeErrands;
		if( n < 0 || n >= errands.Size() || errands[n].errandStringKey == "" )
		{
			Notify( "No notice [" + IntToString( n ) + "] on this board" );
			return;
		}
		key = errands[n].errandStringKey;
		title = NPClean( StripTags( GetLocStringByKeyExt( key ) ) );
		menu.OnTakeQuest( key );	// the board menu's own "take": quest fact, item, sound, tutorial
		Notify( "Took the notice: " + title + ". neuro_quests() shows any new quest" );
	}

	// ----------------------------------------------------------- books and letters

	public function ReadItem( n : int )
	{
		var inv : CInventoryComponent;
		var id : SItemUniqueId;
		var text, label : string;

		if( !InvItemById( n, id ) )
			return;
		inv = thePlayer.GetInventory();
		label = ItemName( id );
		if( !inv.IsItemReadable( id ) )
		{
			Notify( label + " isn't something to read" );
			return;
		}
		// once per letter: the fact goes into the save, so a reload doesn't bring it back
		if( FactsDoesExist( ReadFact( id ) ) )
		{
			Notify( "Neuro has already read " + label );
			return;
		}
		FactsAdd( ReadFact( id ) );
		text = NPClean( StripTags( inv.GetBookText( id ) ) );
		inv.ReadBook( id, true );		// marks it read; some books start quests or add glossary entries
		ShowBook( id, label, inv.GetBookText( id ) );
		if( text == "" )
			Notify( label + " has no text" );
		else
			Notify( label + ": " + text + " (on screen for chat; neuro_close_menu() puts it away)", true );
	}

	public function ReadFact( id : SItemUniqueId ) : string
	{
		return "neuro_read_" + NameToString( thePlayer.GetInventory().GetItemName( id ) );
	}

	// The game's own book window, as when a quest hands Geralt a letter.
	public function ShowBook( id : SItemUniqueId, title : string, text : string )
	{
		bookPopup = new BookPopupFeedback in this;
		bookPopup.SetMessageTitle( title );
		bookPopup.SetMessageText( text );
		bookPopup.curInventory = thePlayer.GetInventory();
		bookPopup.PauseGame = true;
		bookPopup.singleBookMode = true;
		bookPopup.bookItemId = id;
		theGame.RequestMenu( 'PopupMenu', bookPopup );
	}

	// ----------------------------------------------------------- witcher senses, clues

	// Monster-hunting clues (tracks, corpses, blood, traps) are W3MonsterClue and can be
	// examined from script; other quest clues need a walk there and a look.
	public function ClueText() : string
	{
		var ents : array< CGameplayEntity >;
		var lines : array< string >;
		var scores : array< float >;
		var mc : W3MonsterClue;
		var i : int;
		var d : float;
		var line : string;

		FindGameplayEntitiesInRange( ents, thePlayer, 30.0, 200 );
		for( i = 0; i < ents.Size(); i += 1 )
		{
			if( ents[i].GetFocusModeVisibility() != FMV_Clue )
				continue;
			d = VecDistance( thePlayer.GetWorldPosition(), ents[i].GetWorldPosition() );
			mc = (W3MonsterClue)ents[i];		// a cast right after '!' doesn't compile
			if( mc && !mc.GetIsAvailable() )
				continue;
			line = "[" + IntToString( IdOf( ents[i] ) ) + "] ";
			if( !mc )
				line += "clue (walk there and look: it can't be examined from here)";
			else if( mc.GetIsInteractive() )
				line += "clue to examine";
			else
				line += "trace (footprints, blood, scent: found by walking up to it)";
			line += " " + FloatToStringPrec( d, 0 ) + " m " + SideOfPos( ents[i].GetWorldPosition() );
			if( mc && mc.GetWasDetected() )
				line += " [found]";
			lines.PushBack( line );
			scores.PushBack( -d );
		}
		return SortedText( lines, scores, "no clues within 30 m", "clue" );
	}

	// Activate() starts a short 'fast focus' delay, so IsActive() can still be false here:
	// deactivate whenever the probe turned senses on (it also cancels a pending start).
	public function SensesOff()
	{
		var fm : CFocusModeController;

		sensesUntil = 0;
		fm = theGame.GetFocusModeController();
		if( !fm )
			return;
		fm.Deactivate();		// sounds, HUD; returns early unless fully active
		fm.EnableExtendedVisuals( false, 0.5 );
		fm.EnableVisuals( false );
		fm.SetActive( false );
	}

	public function Senses()
	{
		var fm : CFocusModeController;

		fm = theGame.GetFocusModeController();
		// straight on: Activate() goes through the hold-key 'fast focus' delay
		if( fm && !fm.IsActive() )
		{
			fm.SetActive( true );
			fm.EnableVisuals( true );
			fm.EnableExtendedVisuals( true, 0.5 );
		}
		sensesUntil = Now() + 10.0;
		Notify( "Witcher senses (neuro_investigate(id) walks over and examines, neuro_follow_trail() follows a trail of them):<br>" + ClueText() );
	}

	// The nearest trace or clue not found yet (a trail's next step).
	public function NextTrailClue( range : float ) : W3MonsterClue
	{
		var ents : array< CGameplayEntity >;
		var mc, best : W3MonsterClue;
		var i : int;
		var d, bestD : float;

		FindGameplayEntitiesInRange( ents, thePlayer, range, 200, '', 0, NULL, 'W3MonsterClue' );
		bestD = 100000.0;
		for( i = 0; i < ents.Size(); i += 1 )
		{
			mc = (W3MonsterClue)ents[i];
			if( !mc || !mc.GetIsAvailable() || !mc.GetIsVisible() || mc.GetWasDetected() )
				continue;
			d = VecDistance( thePlayer.GetWorldPosition(), mc.GetWorldPosition() );
			if( d < bestD )
			{
				bestD = d;
				best = mc;
			}
		}
		return best;
	}

	// " The quest marker is 40 m north-east" when a quest pin is tracked.
	public function QuestMarkerHint() : string
	{
		var pos : Vector;
		var label : string;

		if( !FindHighlightedQuestPin( pos, label ) )
			return "";
		return " The quest marker is " + DirText( pos ) + " (neuro_follow_quest())";
	}

	// Footprints, blood and scent trails: walk from trace to trace, finding each, until it ends.
	public function FollowTrail()
	{
		var c : W3MonsterClue;

		c = NextTrailClue( 40.0 );
		if( !c )
			c = NextTrailClue( 80.0 );
		if( !c )
		{
			Notify( "No trail here: no unfound clues within 80 m." + QuestMarkerHint() );
			return;
		}
		StartPathWalk( c.GetWorldPosition(), 1.5, "the trail" );
		clueTarget = c;		// after StartPathWalk: it clears targets
		trailOn = true;
		Notify( "Following the trail with witcher senses, " + DirText( c.GetWorldPosition() ) );
	}

	public function Investigate( id : int )
	{
		var e : CGameplayEntity;

		if( id < 0 || id >= known.Size() || !known[id] )
		{
			Notify( "investigate: unknown id " + IntToString( id ) + ", neuro_senses() lists clues" );
			return;
		}
		e = known[id];
		if( VecDistance2D( thePlayer.GetWorldPosition(), e.GetWorldPosition() ) <= 2.0 )
		{
			Examine( e );
			return;
		}
		StartPathWalk( e.GetWorldPosition(), 1.5, "the clue" );
		clueTarget = e;		// after StartPathWalk: it clears targets
	}

	public function Examine( e : CGameplayEntity )
	{
		var clue : W3MonsterClue;
		var comps : array< CComponent >;
		var ic : CInteractionComponent;
		var i : int;
		var action : string;

		clueTarget = NULL;
		clue = (W3MonsterClue)e;
		if( !clue )
		{
			Notify( "Geralt is at the clue, but this kind can only be examined with the interact key" );
			return;
		}
		if( !clue.GetIsInteractive() )
		{
			// footprints, blood, scent: the game finds these when Geralt looks at them up close
			// with his senses on; same effect: quest facts, the next stretch of the trail appears
			if( !clue.GetWasDetected() )
				clue.DetectClue();
			Notify( "Geralt studies the trace" );
			return;
		}
		comps = e.GetComponentsByClassName( 'CInteractionComponent' );
		for( i = 0; i < comps.Size() && action == ""; i += 1 )
		{
			ic = (CInteractionComponent)comps[i];
			if( ic && ic.IsEnabled() )
				action = ic.GetActionName();
		}
		if( action == "" )
			action = "Examine";
		clue.OnInteraction( action, thePlayer );
		Notify( "Examined the clue. Geralt's comment and any quest update follow" );
	}

	// ----------------------------------------------------------- paging long lists

	public function MoreText() : string
	{
		var i : int;
		var text : string;

		if( pageAt >= pageLines.Size() )
			return "Nothing more in the last list";
		for( i = pageAt; i < pageLines.Size() && i < pageAt + 8; i += 1 )
			text += pageLines[i] + "<br>";
		pageAt = i;
		if( pageAt < pageLines.Size() )
			text += "(+" + IntToString( pageLines.Size() - pageAt ) + " more: neuro_more())";
		return text;
	}

	// Stable p numbers: the same map pin keeps its number until Geralt respawns.
	public function PlaceId( pos : Vector, label : string ) : int
	{
		var i : int;

		for( i = 0; i < placePos.Size(); i += 1 )
		{
			if( VecDistance2D( placePos[i], pos ) < 1.0 )
			{
				placeName[i] = label;
				return i;
			}
		}
		placePos.PushBack( pos );
		placeName.PushBack( label );
		return placePos.Size() - 1;
	}

	// ----------------------------------------------------------- menus on screen for chat

	// Open the skill tree / alchemy so chat sees what Neuro does there. Never over a walk,
	// a fight, a scene or another window (a menu pauses the game); the command works anyway.
	public function ShowPanel( what : name )
	{
		var root, cur : CR4MenuBase;
		var tree : CR4CharacterDupeMenu;
		var legacy : CR4CharacterMenu;
		var alch : CR4AlchemyMenu;
		var common : CR4CommonMenu;

		// casts go into locals: a cast right after '!' or inside || doesn't always compile
		cur = CurrentMenu();
		tree = (CR4CharacterDupeMenu)cur;
		legacy = (CR4CharacterMenu)cur;
		alch = (CR4AlchemyMenu)cur;
		if( what == 'skills' && ( tree || legacy ) )
			return;
		if( what == 'alchemy' && alch )
			return;
		if( GetCurrentStateName() != 'NeuroProbe_Idle' || thePlayer.IsInCombat() || theGame.IsDialogOrCutscenePlaying() )
			return;
		root = (CR4MenuBase)theGame.GetGuiManager().GetRootMenu();
		if( root && ( root.GetMenuName() != 'CommonMenu' || ShopMenu() || StashMenu() ) )
			return;		// a shop, stash, popup or Gwent is open: don't switch away from it
		common = (CR4CommonMenu)root;
		if( !common )
		{
			ShowMenu( what );
			return;
		}
		// the game menu is already open on another page: its own page switch (the one
		// "open quest in journal" uses; RequestMenuWithBackground only taps the Flash tab here)
		if( what == 'alchemy' )
			common.OnRequestMenu( 'AlchemyMenu', "" );
		else
			common.OnRequestMenu( 'CharacterMenuDupe', "" );	// swaps to the legacy tree itself if that's on
	}

	// The skill tree on the tab of this skill (sword, signs, alchemy).
	public function ShowSkill( skill : ESkill )
	{
		var dupe : CR4CharacterDupeMenu;

		ShowPanel( 'skills' );
		dupe = (CR4CharacterDupeMenu)CurrentMenu();
		if( dupe )
		{
			dupe.OnSwapTab( skill );
			return;
		}
		pendingSkill = skill;		// the menu is still opening: its OnConfigUI hook applies it
		hasPendingSkill = true;
	}

	public function OnSkillMenuOpened( menu : CR4CharacterDupeMenu )
	{
		if( !hasPendingSkill )
			return;
		hasPendingSkill = false;
		menu.OnSwapTab( pendingSkill );
	}

	// Alchemy with this recipe selected. A freshly opened menu selects its first row itself after
	// loading (in Flash, no script event), so the menu tick selects the recipe a moment later.
	public function ShowRecipe( n : int )
	{
		var alch : CR4AlchemyMenu;

		if( n < 0 || n >= recipeNames.Size() )
			return;
		alch = (CR4AlchemyMenu)CurrentMenu();
		if( alch )
		{
			alch.NeuroSelect( recipeNames[n] );
			return;
		}
		pendingRecipe = recipeNames[n];
		pendingRecipeAt = WallNow();
		ShowPanel( 'alchemy' );
	}

	// From MenuTick: for the first 6 s after opening, keep the recipe selected. Flash picks its
	// first row on its own some time after loading, so re-select whenever that happened.
	public function PendingRecipeTick()
	{
		var alch : CR4AlchemyMenu;

		if( pendingRecipe == '' )
			return;
		if( WallNow() - pendingRecipeAt > 6.0 )
		{
			pendingRecipe = '';
			return;
		}
		alch = (CR4AlchemyMenu)CurrentMenu();
		if( alch && alch.NeuroCurrentTag() != pendingRecipe )
			alch.NeuroSelect( pendingRecipe );
	}

	public function ShowMenu( what : name )
	{
		if( what == 'skills' || what == 'character' )
		{
			// the remaster's skill tree is 'CharacterMenuDupe' unless the legacy tree is switched on
			if( thePlayer.IsActionAllowed( EIAB_OpenCharacterPanel ) )
			{
				if( (bool)theGame.GetInGameConfigWrapper().GetVarValue( 'RemasterCombat', 'UseLegacySkillTree' ) )
					theGame.RequestMenuWithBackground( 'CharacterMenu', 'CommonMenu' );
				else
					theGame.RequestMenuWithBackground( 'CharacterMenuDupe', 'CommonMenu' );
			}
		}
		else if( what == 'alchemy' )
		{
			if( thePlayer.IsActionAllowed( EIAB_OpenAlchemy ) )
				theGame.RequestMenuWithBackground( 'AlchemyMenu', 'CommonMenu' );
		}
		else if( what == 'bestiary' )
		{
			if( thePlayer.IsActionAllowed( EIAB_OpenGlossary ) )
				theGame.RequestMenuWithBackground( 'GlossaryBestiaryMenu', 'CommonMenu' );
		}
		else if( what == 'map' )
		{
			if( thePlayer.IsActionAllowed( EIAB_OpenMap ) )
				theGame.RequestMenuWithBackground( 'MapMenu', 'CommonMenu' );
		}
		else if( thePlayer.IsActionAllowed( EIAB_OpenInventory ) )
			theGame.RequestMenuWithBackground( 'InventoryMenu', 'CommonMenu' );
	}

	// ----------------------------------------------------------- skills

	public function SkillName( skill : ESkill ) : string
	{
		return NPClean( GetLocStringByKeyExt( thePlayer.GetSkillLocalisationKeyName( skill ) ) );
	}

	public function SkillPointsText() : string
	{
		var witcher : W3PlayerWitcher;
		var lm : W3LevelManager;

		witcher = GetWitcherPlayer();
		lm = witcher.levelManager;
		return IntToString( lm.GetPointsFree( ESkillPoint ) ) + " skill points free.";
	}

	public function PathText( p : ESkillPath ) : string
	{
		switch( p )
		{
			case ESP_Sword:		return "Combat";
			case ESP_Signs:		return "Signs";
			case ESP_Alchemy:	return "Alchemy";
			case ESP_Perks:		return "General";
		}
		return "";
	}

	// The remaster has two skill sets; the game shows one tree depending on this setting.
	public function UsesLegacyTree() : bool
	{
		return (bool)theGame.GetInGameConfigWrapper().GetVarValue( 'RemasterCombat', 'UseLegacySkillTree' );
	}

	// Same filter the skill tree menus use (characterMenuDupe.ws / characterMenu.ws).
	public function SkillInTree( sk : SSkill ) : bool
	{
		if( sk.skillPath == ESP_NotSet || sk.skillSubPath == ESSP_NotSet || sk.skillSubPath == ESSP_Core )
			return false;
		if( UsesLegacyTree() )
			return !sk.isReworked;
		return sk.isReworked || sk.isUnchangedLegacy;
	}

	public function SkillIdInTree( id : int ) : bool
	{
		var skills : array< SSkill >;
		var i : int;

		skills = thePlayer.GetPlayerSkills();
		for( i = 0; i < skills.Size(); i += 1 )
		{
			if( (int)skills[i].skillType == id )
				return SkillInTree( skills[i] );
		}
		return false;
	}

	public function SkillsText() : string
	{
		var witcher : W3PlayerWitcher;
		var skills : array< SSkill >;
		var slots : array< SSkillSlot >;
		var i, lvl, locked, nextAt : int;
		var text, learn, owned : string;

		witcher = GetWitcherPlayer();
		slots = thePlayer.GetSkillSlots();
		text = SkillPointsText() + "<br>Slots:";
		nextAt = 100000;
		for( i = 0; i < slots.Size(); i += 1 )
		{
			if( slots[i].unlockedOnLevel > 1000 )
				continue;		// mutation slots, opened by the Blood and Wine mutations instead
			if( !slots[i].unlocked )
			{
				// only what she can use now: locked slots become one line
				locked += 1;
				nextAt = Min( nextAt, slots[i].unlockedOnLevel );
				continue;
			}
			text += " " + IntToString( i + 1 ) + ":";
			if( slots[i].socketedSkill == S_SUndefined )
				text += "empty";
			else
				text += SkillName( slots[i].socketedSkill );
		}
		if( locked > 0 )
			text += " (" + IntToString( locked ) + " more slots open later, the next after " + IntToString( nextAt ) + " skill points spent)";
		skills = thePlayer.GetPlayerSkills();
		for( i = 1; i < skills.Size(); i += 1 )
		{
			if( !SkillInTree( skills[i] ) )
				continue;		// only skills of the tree this game uses
			lvl = witcher.GetBoughtSkillLevel( skills[i].skillType );
			if( witcher.CanLearnSkill( skills[i].skillType ) )
				learn += "<br>[" + IntToString( (int)skills[i].skillType ) + "] " + SkillName( skills[i].skillType ) + " (" + PathText( skills[i].skillPath ) + ", " + IntToString( lvl ) + "/" + IntToString( skills[i].maxLevel ) + ")";
			else if( lvl > 0 && !thePlayer.IsSkillEquipped( skills[i].skillType ) && skills[i].skillPath != ESP_Perks )
				owned += "<br>[" + IntToString( (int)skills[i].skillType ) + "] " + SkillName( skills[i].skillType ) + " (" + IntToString( lvl ) + "/" + IntToString( skills[i].maxLevel ) + ")";
		}
		if( learn != "" )
			text += "<br>Can learn (neuro_learn(id, slot)):" + learn;
		else
			text += "<br>Nothing to learn right now (skill points come with levels and places of power)";
		if( owned != "" )
			text += "<br>Learned but not in a slot (neuro_slot_skill(id, slot)):" + owned;
		return text;
	}

	public function SkillInfo( id : int )
	{
		var skill : ESkill;
		skill = (ESkill)id;
		Notify( SkillName( skill ) + ": " + NPClean( GetLocStringByKeyExt( thePlayer.GetSkillLocalisationKeyDescription( skill ) ) ) );
	}

	public function RefreshCharacterMenu()
	{
		var menu : CR4CharacterMenu;
		var dupe : CR4CharacterDupeMenu;

		menu = (CR4CharacterMenu)CurrentMenu();
		if( menu )
			menu.UpdateData( true );
		dupe = (CR4CharacterDupeMenu)CurrentMenu();
		if( dupe )
			dupe.UpdateData( true );
	}

	// slot 1..N from neuro_skills; 0 = don't put it in a slot
	public function SlotSkill( id : int, slot : int ) : bool
	{
		var skill : ESkill;
		var slots : array< SSkillSlot >;

		skill = (ESkill)id;
		slots = thePlayer.GetSkillSlots();
		if( !SkillIdInTree( id ) )
		{
			Notify( "Skill " + IntToString( id ) + " isn't in Geralt's skill tree" );
			return false;
		}
		if( slot < 1 || slot > slots.Size() || !slots[slot - 1].unlocked )
		{
			Notify( "No unlocked skill slot " + IntToString( slot ) );
			return false;
		}
		if( thePlayer.GetSkillLevel( skill ) <= 0 )
		{
			Notify( SkillName( skill ) + " isn't learned yet" );
			return false;
		}
		if( thePlayer.IsSkillEquipped( skill ) )
			thePlayer.UnequipSkill( thePlayer.GetSkillSlotID( skill ) );
		thePlayer.EquipSkill( skill, slots[slot - 1].id );
		RefreshCharacterMenu();
		Notify( SkillName( skill ) + " is in slot " + IntToString( slot ) );
		return true;
	}

	public function Learn( id : int, slot : int )
	{
		var skill : ESkill;

		skill = (ESkill)id;
		if( !SkillIdInTree( id ) )
		{
			Notify( "Skill " + IntToString( id ) + " isn't in Geralt's skill tree. neuro_skills() lists what he can learn" );
			return;
		}
		if( thePlayer.IsInCombat() )
		{
			Notify( "Can't learn skills during a fight" );
			return;
		}
		if( !GetWitcherPlayer().CanLearnSkill( skill ) )
		{
			Notify( "Can't learn " + SkillName( skill ) + ": not enough points, earlier skills missing, or maxed. " + SkillPointsText() );
			return;
		}
		thePlayer.AddSkill( skill );
		Notify( "Learned " + SkillName( skill ) + " (level " + IntToString( GetWitcherPlayer().GetBoughtSkillLevel( skill ) ) + "). " + SkillPointsText() );
		if( slot > 0 )
			SlotSkill( id, slot );
		else
			RefreshCharacterMenu();
	}

	// ----------------------------------------------------------- mutagens
	// Four mutagen slots, each tied to a group of three skill slots. A mutagen gives a bonus by
	// colour (red attack power, green vitality, blue sign intensity), multiplied by 1 + the
	// number of skills of its colour in its group (the game's MutagensSyngergyBonusUpdate).

	public function ColorWord( c : ESkillColor ) : string
	{
		switch( c )
		{
			case SC_Red:		return "red";
			case SC_Green:		return "green";
			case SC_Blue:		return "blue";
			case SC_Yellow:		return "white";
			case SC_RedBlue:	return "red/blue";
			case SC_RedGreen:	return "red/green";
			case SC_BlueGreen:	return "blue/green";
			case SC_RedWhite:	return "red/white";
			case SC_GreenWhite:	return "green/white";
			case SC_BlueWhite:	return "blue/white";
		}
		return "no colour";
	}

	public function MutagenEffect( c : ESkillColor ) : string
	{
		if( c == SC_Red )		return "attack power";
		if( c == SC_Green )		return "vitality";
		if( c == SC_Blue )		return "sign intensity";
		if( c == SC_Yellow )	return "rare: boosts every colour";
		return "";
	}

	public function ColorMatches( skillColor : ESkillColor, mutColor : ESkillColor ) : bool
	{
		if( mutColor == SC_None || skillColor == SC_None )
			return false;
		if( mutColor == SC_Yellow || skillColor == mutColor )
			return true;
		if( mutColor == SC_Red )
			return skillColor == SC_RedBlue || skillColor == SC_RedGreen || skillColor == SC_RedWhite;
		if( mutColor == SC_Green )
			return skillColor == SC_RedGreen || skillColor == SC_BlueGreen || skillColor == SC_GreenWhite;
		if( mutColor == SC_Blue )
			return skillColor == SC_RedBlue || skillColor == SC_BlueGreen || skillColor == SC_BlueWhite;
		return false;
	}

	// Skills in a mutagen's group that share its colour.
	public function GroupMatches( groupID : int, mutColor : ESkillColor ) : int
	{
		var slots : array< SSkillSlot >;
		var i, n : int;

		slots = thePlayer.GetSkillSlots();
		for( i = 0; i < slots.Size(); i += 1 )
		{
			if( slots[i].groupID == groupID && slots[i].unlocked && slots[i].socketedSkill != S_SUndefined
				&& ColorMatches( thePlayer.GetSkillColor( slots[i].socketedSkill ), mutColor ) )
				n += 1;
		}
		return n;
	}

	public function GroupSkillsText( groupID : int ) : string
	{
		var slots : array< SSkillSlot >;
		var i : int;
		var text : string;

		slots = thePlayer.GetSkillSlots();
		for( i = 0; i < slots.Size(); i += 1 )
		{
			if( slots[i].groupID != groupID || !slots[i].unlocked || slots[i].socketedSkill == S_SUndefined )
				continue;
			if( text != "" )
				text += ", ";
			text += SkillName( slots[i].socketedSkill ) + " (" + ColorWord( thePlayer.GetSkillColor( slots[i].socketedSkill ) ) + ")";
		}
		if( text == "" )
			return "no skills in it yet";
		return text;
	}

	// Mutagen slots open with skill points earned (used + free), like skill slots.
	public function MutagenSlotOpen( unlockAt : int ) : bool
	{
		var witcher : W3PlayerWitcher;
		var lm : W3LevelManager;

		witcher = GetWitcherPlayer();
		lm = witcher.levelManager;
		return lm.GetPointsUsed( ESkillPoint ) + lm.GetPointsFree( ESkillPoint ) >= unlockAt;
	}

	public function IsSlottedMutagen( id : SItemUniqueId ) : bool
	{
		var muts : array< SMutagenSlot >;
		var i : int;

		muts = thePlayer.GetPlayerSkillMutagens();
		for( i = 0; i < muts.Size(); i += 1 )
			if( muts[i].item == id )
				return true;
		return false;
	}

	public function MutagensText() : string
	{
		var muts : array< SMutagenSlot >;
		var inv : CInventoryComponent;
		var all : array< SItemUniqueId >;
		var c : ESkillColor;
		var i, k, best, bestN, n, spare, lockedM : int;
		var text, line : string;

		muts = thePlayer.GetPlayerSkillMutagens();
		inv = thePlayer.GetInventory();
		text = "Mutagen slots (every skill of the mutagen's colour in the linked skill slots adds the bonus again: 1 match = 2x, up to 4x):";
		for( i = 0; i < muts.Size(); i += 1 )
		{
			if( !MutagenSlotOpen( muts[i].unlockedAtLevel ) )
			{
				lockedM += 1;
				continue;
			}
			line = "<br>M" + IntToString( i + 1 ) + ": ";
			if( inv.IsIdValid( muts[i].item ) )
			{
				c = inv.GetSkillMutagenColor( muts[i].item );
				line += ItemName( muts[i].item ) + " (" + ColorWord( c ) + ", +" + MutagenEffect( c ) + " x" + IntToString( GroupMatches( muts[i].skillGroupID, c ) + 1 ) + ")";
			}
			else
				line += "empty";
			text += line + " - linked skills: " + GroupSkillsText( muts[i].skillGroupID );
		}
		if( lockedM > 0 )
			text += "<br>(" + IntToString( lockedM ) + " more mutagen slots open as Geralt spends skill points)";

		inv.GetAllItems( all );
		for( k = 0; k < all.Size(); k += 1 )
		{
			if( !inv.ItemHasTag( all[k], 'MutagenIngredient' ) || IsSlottedMutagen( all[k] ) )
				continue;
			c = inv.GetSkillMutagenColor( all[k] );
			if( c == SC_None )
				continue;		// decoction ingredients like "Nightwraith mutagen" don't go in slots
			if( spare == 0 )
				text += "<br>Spare mutagens (neuro_slot_mutagen(id, slot)):";
			spare += 1;
			line = "<br>[" + IntToString( InvId( all[k] ) ) + "] " + ItemName( all[k] );
			if( inv.GetItemQuantity( all[k] ) > 1 )
				line += " x" + IntToString( inv.GetItemQuantity( all[k] ) );
			line += " (" + ColorWord( c ) + ": +" + MutagenEffect( c ) + ")";
			best = -1;
			bestN = -1;
			for( i = 0; i < muts.Size(); i += 1 )
			{
				if( !MutagenSlotOpen( muts[i].unlockedAtLevel ) )
					continue;
				n = GroupMatches( muts[i].skillGroupID, c );
				if( n > bestN )
				{
					best = i;
					bestN = n;
				}
			}
			if( best >= 0 )
				line += ", best in M" + IntToString( best + 1 ) + " (x" + IntToString( bestN + 1 ) + ")";
			text += line;
		}
		if( spare == 0 )
			text += "<br>No spare mutagens (monsters drop them; alchemy turns 3 lesser into 1 better: neuro_alchemy)";
		return text;
	}

	public function SlotMutagen( n : int, slot : int )
	{
		var id : SItemUniqueId;
		var muts : array< SMutagenSlot >;
		var inv : CInventoryComponent;
		var c : ESkillColor;
		var done : bool;

		if( !InvItemById( n, id ) )
			return;
		inv = thePlayer.GetInventory();
		c = inv.GetSkillMutagenColor( id );
		muts = thePlayer.GetPlayerSkillMutagens();
		if( c == SC_None )
			Notify( ItemName( id ) + " isn't a skill mutagen" );
		else if( thePlayer.IsInCombat() )
			Notify( "Can't change mutagens during a fight" );
		else if( slot < 1 || slot > muts.Size() )
			Notify( "Mutagen slots are M1 to M" + IntToString( muts.Size() ) );
		else if( !MutagenSlotOpen( muts[slot - 1].unlockedAtLevel ) )
			Notify( "Mutagen slot M" + IntToString( slot ) + " is locked (opens after " + IntToString( muts[slot - 1].unlockedAtLevel ) + " skill points)" );
		else
		{
			done = GetWitcherPlayer().EquipItemInGivenSlot( id, muts[slot - 1].equipmentSlot, false );
			RefreshCharacterMenu();
			if( done )
				Notify( "Put " + ItemName( id ) + " in M" + IntToString( slot ) + ": +" + MutagenEffect( c ) + " x" + IntToString( GroupMatches( muts[slot - 1].skillGroupID, c ) + 1 ) + " (linked skills: " + GroupSkillsText( muts[slot - 1].skillGroupID ) + ")" );
			else
				Notify( "Couldn't put " + ItemName( id ) + " in M" + IntToString( slot ) );
		}
	}

	public function RemoveMutagen( slot : int )
	{
		var muts : array< SMutagenSlot >;
		var inv : CInventoryComponent;
		var label : string;

		muts = thePlayer.GetPlayerSkillMutagens();
		inv = thePlayer.GetInventory();
		if( slot < 1 || slot > muts.Size() || !inv.IsIdValid( muts[slot - 1].item ) )
		{
			Notify( "No mutagen in M" + IntToString( slot ) );
			return;
		}
		if( thePlayer.IsInCombat() )
		{
			Notify( "Can't change mutagens during a fight" );
			return;
		}
		label = ItemName( muts[slot - 1].item );
		GetWitcherPlayer().UnequipItemFromSlot( muts[slot - 1].equipmentSlot );
		RefreshCharacterMenu();
		Notify( "Took " + label + " out of M" + IntToString( slot ) );
	}

	// One line when a free, open slot could take a spare mutagen.
	public function MutagenHint() : string
	{
		var muts : array< SMutagenSlot >;
		var inv : CInventoryComponent;
		var all : array< SItemUniqueId >;
		var i, k, freeSlot : int;

		muts = thePlayer.GetPlayerSkillMutagens();
		inv = thePlayer.GetInventory();
		freeSlot = -1;
		for( i = 0; i < muts.Size() && freeSlot < 0; i += 1 )
			if( MutagenSlotOpen( muts[i].unlockedAtLevel ) && !inv.IsIdValid( muts[i].item ) )
				freeSlot = i;
		if( freeSlot < 0 )
			return "";
		inv.GetAllItems( all );
		for( k = 0; k < all.Size(); k += 1 )
		{
			if( inv.ItemHasTag( all[k], 'MutagenIngredient' ) && inv.GetSkillMutagenColor( all[k] ) != SC_None && !IsSlottedMutagen( all[k] ) )
				return "<br>Mutagen slot M" + IntToString( freeSlot + 1 ) + " is empty and Geralt has " + ItemName( all[k] ) + ": neuro_mutagens() shows where it fits best";
		}
		return "";
	}

	// ----------------------------------------------------------- alchemy

	public function AlchemyText( optional showAll : bool ) : string
	{
		var mgr : W3AlchemyManager;
		var recipes : array< SAlchemyRecipe >;
		var inv : CInventoryComponent;
		var i, j, have, owned, missing : int;
		var text, line, miss : string;
		var exc : EAlchemyExceptions;

		mgr = new W3AlchemyManager in this;
		mgr.Init();
		recipes = mgr.GetRecipes( false );
		inv = thePlayer.GetInventory();
		recipeNames.Clear();
		for( i = 0; i < recipes.Size(); i += 1 )
		{
			recipeNames.PushBack( recipes[i].recipeName );
			line = "[" + IntToString( i ) + "] " + NPClean( GetLocStringByKeyExt( inv.GetItemLocalizedNameByName( recipes[i].cookedItemName ) ) );
			exc = mgr.CanCookRecipe( recipes[i].recipeName );
			if( !showAll && exc == EAE_CannotCookMore )
			{
				owned += 1;
				continue;
			}
			if( !showAll && ( exc == EAE_MissingIngredient || exc == EAE_NotEnoughIngredients ) )
			{
				missing += 1;
				continue;
			}
			if( exc == EAE_NoException )
				line += ": can brew";
			else if( exc == EAE_CannotCookMore )
				line += ": already have it";
			else if( exc == EAE_MissingIngredient || exc == EAE_NotEnoughIngredients )
			{
				miss = "";
				for( j = 0; j < recipes[i].requiredIngredients.Size(); j += 1 )
				{
					have = inv.GetItemQuantityByName( recipes[i].requiredIngredients[j].itemName );
					if( have < recipes[i].requiredIngredients[j].quantity )
						miss += " " + NPClean( GetLocStringByKeyExt( inv.GetItemLocalizedNameByName( recipes[i].requiredIngredients[j].itemName ) ) ) + " " + IntToString( have ) + "/" + IntToString( recipes[i].requiredIngredients[j].quantity );
				}
				line += ": missing" + miss;
			}
			else if( exc == EAE_InCombat )
				line += ": not during a fight";
			else
				line += ": can't brew now";
			text += line + "<br>";
		}
		if( recipes.Size() == 0 )
			text = "No recipes known yet (buy or find alchemy formulae)<br>";
		else if( text == "" )
			text = "Nothing to brew right now<br>";
		if( owned > 0 )
			text += IntToString( owned ) + " already in the bags (they refill when meditating)<br>";
		if( missing > 0 )
			text += IntToString( missing ) + " missing ingredients (neuro_alchemy(all) lists them)<br>";
		delete mgr;
		return "Alchemy (neuro_brew(id)):<br>" + text;
	}

	public function Brew( n : int )
	{
		var mgr : W3AlchemyManager;
		var exc : EAlchemyExceptions;
		var recipe : SAlchemyRecipe;
		var label : string;
		var menu : CR4AlchemyMenu;

		if( n < 0 || n >= recipeNames.Size() )
		{
			Notify( "brew: no recipe " + IntToString( n ) + ", list them with neuro_alchemy first" );
			return;
		}
		mgr = new W3AlchemyManager in this;
		mgr.Init();
		mgr.GetRecipe( recipeNames[n], recipe );
		label = NPClean( GetLocStringByKeyExt( thePlayer.GetInventory().GetItemLocalizedNameByName( recipe.cookedItemName ) ) );
		exc = mgr.CanCookRecipe( recipeNames[n] );
		if( exc == EAE_NoException )
		{
			mgr.CookItem( recipeNames[n] );
			menu = (CR4AlchemyMenu)CurrentMenu();
			if( menu )
				menu.NeuroRefresh();
			Notify( "Brewed " + label + MutagenHint() );
		}
		else if( exc == EAE_CannotCookMore )
			Notify( "Geralt already has " + label + " (it refills when meditating)" );
		else
			Notify( "Can't brew " + label + " now. " + AlchemyText() );
		delete mgr;
	}

	// ----------------------------------------------------------- death loops

	public function DefeatAdvice() : string
	{
		if( defeatStreak <= 1 )
			return BestiaryHint();
		if( defeatStreak == 2 )
			return "Second loss in a row to " + lastDefeatKey + ". Prepare before engaging: drink potions (neuro_potions), use the right sword, the signs it's weak to. " + BestiaryHint();
		return IntToString( defeatStreak ) + " losses in a row to " + lastDefeatKey + ": this fight is too hard right now. After the reload, run (threat choice 2 or neuro_retreat), get stronger on other quests (neuro_quests), brew potions (neuro_alchemy), then come back.";
	}

	public function LoopHint( a : CActor ) : string
	{
		if( defeatStreak >= 2 && NPClean( a.GetDisplayName() ) == lastDefeatKey )
			return "<br>Geralt lost to " + lastDefeatKey + " " + IntToString( defeatStreak ) + " times in a row: running (2) is recommended.";
		return "";
	}

	// Quest rewards handed over in a scene: same "better gear" check as looting.
	public function OnSceneItem( itemName : name, qty : int )
	{
		var label : string;

		if( itemName == 'experience' )
			return;
		label = NPClean( GetLocStringByKeyExt( thePlayer.GetInventory().GetItemLocalizedNameByName( itemName ) ) );
		if( qty > 1 )
			label += " x" + IntToString( qty );
		Notify( "Received " + label + BetterGearText() );
	}

	// Something worth a reaction about a kill (for Neuro's commentary): a finisher, a much stronger
	// enemy, or Geralt barely alive. Empty when it was an ordinary kill.
	public function KillMoment( a : CActor ) : string
	{
		var npc : CNewNPC;
		var t : string;
		var diff : int;

		npc = (CNewNPC)a;
		if( npc && npc.IsInFinisherAnim() )
			t += " Finished with a finisher!";
		// the game's own boss test (actor.ws): a boss ability, or a contract's monster
		if( npc && ( npc.GetCharacterStats().HasAbilityWithTag( 'Boss' ) || (W3MonsterHuntNPC)npc ) )
			t += " Contract/boss down!";
		if( npc )
		{
			diff = npc.GetLevel() - thePlayer.GetLevel();
			if( diff >= 3 )
				t += " A big kill: it was " + IntToString( diff ) + " levels above Geralt!";
		}
		if( thePlayer.GetStatPercents( BCS_Vitality ) < 0.15 )
			t += " Close call: Geralt is down to " + Pct( thePlayer.GetStatPercents( BCS_Vitality ) ) + ".";
		return t;
	}

	// What's within 8 m once a walk arrives: people, doors, notice boards, clues, containers with
	// something in them. Empty when there's nothing.
	public function AroundText() : string
	{
		var ents : array< CGameplayEntity >;
		var items : array< SItemUniqueId >;
		var npc : CNewNPC;
		var cont : W3Container;
		var door : CDoorComponent;
		var merchant : W3MerchantComponent;
		var names, nm, t : string;
		var k, people, doors, locked, boards, clues, boxes, herbs, posts : int;

		FindGameplayEntitiesInRange( ents, thePlayer, 8.0, 40 );
		for( k = 0; k < ents.Size(); k += 1 )
		{
			npc = (CNewNPC)ents[k];
			cont = (W3Container)ents[k];
			if( npc )
			{
				if( npc.IsAlive() && npc.GetVisibility() && !npc.IsHorse() )
				{
					people += 1;
					if( people <= 4 )
					{
						nm = NPClean( npc.GetDisplayName() );
						merchant = (W3MerchantComponent)npc.GetComponentByClassName( 'W3MerchantComponent' );
						if( merchant && RoleLabel( merchant.GetMapPinType() ) != "" )
							nm += " (" + RoleLabel( merchant.GetMapPinType() ) + ")";
						if( names != "" )
							names += ", ";
						names += nm;
					}
				}
			}
			else if( (W3NoticeBoard)ents[k] )
				boards += 1;
			else if( (W3MonsterClue)ents[k] )
				clues += 1;
			else if( (W3FastTravelEntity)ents[k] )
				posts += 1;
			else if( cont )
			{
				// same filter as the containers list: herbs counted on their own
				if( !cont.disableLooting && !cont.IsEmpty() )
				{
					items = VisibleItems( cont );
					if( items.Size() > 0 )
					{
						if( (W3Herb)cont )
							herbs += 1;
						else
							boxes += 1;
					}
				}
			}
			else
			{
				// closed doors within 5 m only: open doorways are just clutter
				door = (CDoorComponent)ents[k].GetComponentByClassName( 'CDoorComponent' );
				if( door && !door.IsOpen() && VecDistance( thePlayer.GetWorldPosition(), ents[k].GetWorldPosition() ) <= 5.0 )
				{
					doors += 1;
					if( door.IsLocked() )
						locked += 1;
				}
			}
		}
		if( people > 4 )
			names += " and " + IntToString( people - 4 ) + " more";
		if( names != "" )
			t = names;
		if( doors > 0 )
		{
			t += ListSep( t ) + IntToString( doors ) + " closed door(s)";
			if( locked > 0 )
				t += " (" + IntToString( locked ) + " locked)";
		}
		if( boards > 0 )
			t += ListSep( t ) + "a notice board";
		if( posts > 0 )
			t += ListSep( t ) + "a signpost";
		if( clues > 0 )
			t += ListSep( t ) + IntToString( clues ) + " clue(s)";
		if( boxes > 0 )
			t += ListSep( t ) + IntToString( boxes ) + " container(s) with something in them";
		if( herbs > 0 )
			t += ListSep( t ) + IntToString( herbs ) + " herb(s)";
		if( t == "" )
			return "";
		return " Around here: " + t + ".";
	}

	function ListSep( t : string ) : string
	{
		if( t == "" )
			return "";
		return "; ";
	}

	public function StanceText() : string
	{
		if( fightStance == 1 )
			return "defensive (light attacks, steps aside when an attack comes)";
		if( fightStance == 2 )
			return "signs (keeps distance, casts the equipped sign whenever stamina allows)";
		return "aggressive (presses the attack; heavy if you asked for heavy)";
	}

	public function OnEnemyKilled( a : CActor )
	{
		if( defeatStreak > 0 && NPClean( a.GetDisplayName() ) == lastDefeatKey )
		{
			Notify( "Revenge! Beat " + lastDefeatKey + " after losing to it " + IntToString( defeatStreak ) + " times" );
			defeatStreak = 0;
		}
	}

	// ----------------------------------------------------------- menu watchdog
	// Skyrim's Neuro softlocked in menus several times. Any menu left with no command for
	// 45 s gets closed (neuro_menu_watchdog(0) turns this off, e.g. while you play yourself).
	public function MenuTick()
	{
		var root : CR4Menu;
		var book : BookPopupFeedback;
		var nm : name;
		var secs : float;

		NPGwentTick();
		PopupTick();
		PendingRecipeTick();
		CiriSwitchTick();
		HorseTick();
		if( menuWatchOff || !thePlayer )
		{
			menuSince = 0;
			return;
		}
		// tutorial popups hold the game until "Continue": Neuro got the text when it appeared;
		// if she says nothing for 30 s, continue for her
		if( TutorialOpen() )
		{
			if( menuSince <= 0 )
				menuSince = WallNow();
			if( WallNow() - MaxF( menuSince, lastActivity ) > 30.0 )
			{
				menuSince = 0;
				Notify( "No answer: continuing the tutorial" );
				ContinueTutorial();
			}
			return;
		}
		root = theGame.GetGuiManager().GetRootMenu();
		if( !root )
		{
			menuSince = 0;
			return;
		}
		nm = root.GetMenuName();
		if( nm == 'DeathScreenMenu' )
		{
			if( menuSince <= 0 )
				menuSince = WallNow();
			if( WallNow() - MaxF( menuSince, lastActivity ) > 20.0 )
			{
				menuSince = 0;
				Notify( "Continuing from the last checkpoint" );
				ContinueAfterDeath();
			}
			return;
		}
		book = (BookPopupFeedback)root.GetMenuInitData();
		if( nm == 'PopupMenu' && book )
		{
			if( menuSince <= 0 )
				menuSince = WallNow();
			secs = menuWatchSecs;
			if( secs <= 0 )
				secs = 45.0;
			if( WallNow() - MaxF( menuSince, lastActivity ) > secs )
			{
				menuSince = 0;
				root.CloseMenu();
				Notify( "Put the letter away" );
			}
			return;
		}
		if( nm == 'PopupMenu' && SliderPopup() )
		{
			if( menuSince <= 0 )
				menuSince = WallNow();
			secs = menuWatchSecs;
			if( secs <= 0 )
				secs = 45.0;
			if( WallNow() - MaxF( menuSince, lastActivity ) > secs )
			{
				menuSince = 0;
				Notify( "No answer for " + FloatToStringPrec( secs, 0 ) + " s: taking the safe choice" );
				Haggle( 0, true );
			}
			return;
		}
		if( nm != 'CommonMenu' && nm != 'CharacterMenu' )
		{
			menuSince = 0;
			return;
		}
		if( menuSince <= 0 )
			menuSince = WallNow();
		secs = menuWatchSecs;
		if( secs <= 0 )
			secs = 45.0;
		if( WallNow() - MaxF( menuSince, lastActivity ) > secs )
		{
			menuSince = 0;
			root.CloseMenu();
			Notify( "Closed the menu: no command for " + FloatToStringPrec( secs, 0 ) + " s" );
		}
	}

	// ----------------------------------------------------------- haggling / bet sliders
	// Contract rewards, price haggling and bets open a slider popup from dialogue.

	public function SliderPopup() : DialogueSliderData
	{
		var root : CR4Menu;

		root = theGame.GetGuiManager().GetRootMenu();
		if( !root || root.GetMenuName() != 'PopupMenu' )
			return NULL;
		return (DialogueSliderData)root.GetMenuInitData();
	}

	// value: the amount; safe: ignore value and take the answer that can't go wrong
	// (the base offer / asking price, or the smallest bet).
	public function Haggle( value : int, safe : bool )
	{
		var data : DialogueSliderData;
		var module : CR4HudModuleDialog;
		var res : ENegotiationResult;
		var v : int;
		var bet, reverse : bool;

		data = SliderPopup();
		if( !data || !data.dialogueRef )
		{
			Notify( "haggle: no haggling or bet popup is open" );
			return;
		}
		module = data.dialogueRef;
		bet = module.NeuroIsBet();
		reverse = module.NeuroIsReverse();
		v = value;
		if( safe )
		{
			if( reverse )
				v = data.maxValue;
			else
				v = data.minValue;
		}
		if( v < data.minValue )
			v = data.minValue;
		if( v > data.maxValue )
			v = data.maxValue;
		if( bet && v > thePlayer.GetMoney() )
		{
			Notify( "Geralt only has " + IntToString( thePlayer.GetMoney() ) + " crowns to bet" );
			return;
		}
		data.currentValue = v;
		data.OnUserFeedback( "enter-gamepad_A" );		// the popup's own Accept: result, then close
		if( bet )
		{
			Notify( "Bet " + IntToString( v ) + " crowns" );
			return;
		}
		res = module.NeuroLastResult();
		if( res == WeHaveDeal )
			Notify( "Deal at " + IntToString( v ) + " crowns" );
		else if( res == PrettyClose )
			Notify( "Offer " + IntToString( v ) + ": close, but no deal. They're a bit annoyed (anger " + FloatToStringPrec( module.anger, 0 ) + "/100)" );
		else if( res == TooMuch )
			Notify( "Offer " + IntToString( v ) + ": way off, they're getting angry (anger " + FloatToStringPrec( module.anger, 0 ) + "/100)" );
		else
			Notify( "They're fed up: haggling is over" );
	}

	// ----------------------------------------------------------- weight, junk, stash

	public function WeightText() : string
	{
		var w : W3PlayerWitcher;
		var horse : bool;

		if( IsCiri() )
			return "";
		w = GetWitcherPlayer();
		return "weight " + FloatToStringPrec( w.GetEncumbrance(), 0 ) + "/" + FloatToStringPrec( w.GetMaxRunEncumbrance( horse ), 0 );
	}

	public function WeightWarning() : string
	{
		var w : W3PlayerWitcher;
		var horse : bool;
		var enc, maxE : float;

		if( IsCiri() )
			return "";
		w = GetWitcherPlayer();
		enc = w.GetEncumbrance();
		maxE = w.GetMaxRunEncumbrance( horse );
		if( maxE <= 0 )
			return "";
		if( enc > maxE )
			return "<br>OVERLOADED (" + WeightText() + "): Geralt can't run. Sell junk at a merchant (neuro_sell_junk) or stash things, don't just drop them";
		if( enc > maxE * 0.9 )
			return "<br>Nearly overloaded (" + WeightText() + "): sell junk at the next merchant (neuro_sell_junk)";
		return "";
	}

	public function SellJunk()
	{
		var shop : CR4InventoryMenu;
		var before : int;

		shop = ShopMenu();
		if( !shop )
		{
			Notify( "sell_junk: open a shop first (talk to a merchant, choose [Shop])" );
			return;
		}
		before = thePlayer.GetMoney();
		shop.OnSellAllJunk();
		shop.UpdateData();
		Notify( "Sold junk for " + IntToString( thePlayer.GetMoney() - before ) + " crowns. Geralt has " + IntToString( thePlayer.GetMoney() ) + ", " + WeightText() );
	}

	public function StashMenu() : CR4InventoryMenu
	{
		var menu : CR4InventoryMenu;

		menu = (CR4InventoryMenu)CurrentMenu();
		if( menu && menu.NeuroIsStash() )
			return menu;
		return NULL;
	}

	// Stashes sit in inns and Geralt's homes; walk to the nearest and open it.
	public function OpenStash()
	{
		var ents : array< CGameplayEntity >;
		var st, best : W3Stash;
		var i : int;
		var d, bestD : float;

		FindGameplayEntitiesInRange( ents, thePlayer, 60.0, 20, '', 0, NULL, 'W3Stash' );
		bestD = 1000.0;
		for( i = 0; i < ents.Size(); i += 1 )
		{
			st = (W3Stash)ents[i];
			d = VecDistance( thePlayer.GetWorldPosition(), ents[i].GetWorldPosition() );
			if( st && d < bestD )
			{
				best = st;
				bestD = d;
			}
		}
		if( !best )
		{
			Notify( "No stash within 60 m: stashes are in inns and Geralt's homes" );
			return;
		}
		if( bestD <= 2.5 )
		{
			stashTarget = best;
			UseStash();
			return;
		}
		StartPathWalk( best.GetWorldPosition(), 2.0, "stash" );
		walkEntity = best;
		stashTarget = best;
	}

	public function UseStash()
	{
		var st : W3Stash;

		st = stashTarget;
		stashTarget = NULL;
		if( !st )
		{
			Notify( "stash: no stash picked, neuro_stash_open() finds the nearest one" );
			return;
		}
		// no GotoState here: called from the walk's own entry function, a state change would
		// kill it on the spot (that's how the stash never opened); the walk ends by itself
		st.OnInteraction( "", thePlayer );
		Notify( "Stash open: neuro_stash(id, qty) stores, neuro_unstash(id, qty) takes back. " + StashText() );
	}

	public function StashText() : string
	{
		var inv : CInventoryComponent;
		var all : array< SItemUniqueId >;
		var i : int;
		var text : string;

		inv = GetWitcherPlayer().GetHorseManager().GetInventoryComponent();
		inv.GetAllItems( all );
		stashItems.Clear();
		for( i = 0; i < all.Size(); i += 1 )
		{
			if( inv.ItemHasTag( all[i], 'NoShow' ) )
				continue;
			stashItems.PushBack( all[i] );
			if( stashItems.Size() <= 30 )
				text += "<br>[" + IntToString( stashItems.Size() - 1 ) + "] " + NPClean( GetLocStringByKeyExt( inv.GetItemLocalizedNameByUniqueID( all[i] ) ) ) + " x" + IntToString( inv.GetItemQuantity( all[i] ) );
		}
		if( stashItems.Size() == 0 )
			return "The stash is empty.";
		return "In the stash:" + text;
	}

	public function Stash( n : int, qty : int )
	{
		var id : SItemUniqueId;
		var menu : CR4InventoryMenu;
		var inv : CInventoryComponent;
		var q : int;
		var label : string;

		if( !InvItemById( n, id ) )
			return;
		menu = StashMenu();
		if( !menu )
		{
			Notify( "stash: open the stash first (neuro_stash_open)" );
			return;
		}
		inv = thePlayer.GetInventory();
		if( GetWitcherPlayer().IsItemEquipped( id ) || inv.IsItemQuest( id ) || inv.IsItemAlchemyItem( id ) )
		{
			Notify( "Can't stash " + ItemName( id ) + " (equipped, quest, or a potion/bomb/oil)" );
			return;
		}
		q = qty;
		if( q <= 0 || q > inv.GetItemQuantity( id ) )
			q = inv.GetItemQuantity( id );
		label = ItemName( id );
		menu.handleMoveToStashQuantity( id, q );
		menu.UpdateData();
		Notify( "Stashed " + label + " x" + IntToString( q ) + ", " + WeightText() + ". " + StashText() );
	}

	public function Unstash( n : int, qty : int )
	{
		var inv : CInventoryComponent;
		var menu : CR4InventoryMenu;
		var q : int;
		var label : string;

		menu = StashMenu();
		if( !menu )
		{
			Notify( "unstash: open the stash first (neuro_stash_open)" );
			return;
		}
		inv = GetWitcherPlayer().GetHorseManager().GetInventoryComponent();
		if( n < 0 || n >= stashItems.Size() || !inv.IsIdValid( stashItems[n] ) )
		{
			Notify( "No stash item " + IntToString( n ) + ". " + StashText() );
			return;
		}
		q = qty;
		if( q <= 0 || q > inv.GetItemQuantity( stashItems[n] ) )
			q = inv.GetItemQuantity( stashItems[n] );
		label = NPClean( GetLocStringByKeyExt( inv.GetItemLocalizedNameByUniqueID( stashItems[n] ) ) );
		// the menu's own take keeps both grids in sync; part of a stack needs the stash grid updated
		if( q >= inv.GetItemQuantity( stashItems[n] ) )
			menu.TakeItemFromStash( stashItems[n] );
		else
		{
			GetWitcherPlayer().GetHorseManager().MoveItemFromHorse( stashItems[n], q );
			menu.StashUpdateItem( stashItems[n] );
			menu.UpdateData();
		}
		Notify( "Took " + label + " x" + IntToString( q ) + " from the stash, " + WeightText() + ". " + StashText() );
	}

	// ----------------------------------------------------------- quests

	// Recommended level, read the way the quest journal does.
	public function QuestLevel( q : CJournalQuest ) : int
	{
		var questLevels : C2dArray;
		var i, j, count, rows, lvl : int;
		var questName : name;
		var base : string;

		base = q.baseName;
		count = theGame.questLevelsContainer.Size();
		for( i = 0; i < count; i += 1 )
		{
			questLevels = theGame.questLevelsContainer[i];
			rows = questLevels.GetNumRows();
			for( j = 0; j < rows; j += 1 )
			{
				questName = questLevels.GetValueAtAsName( 0, j );
				if( NameToString( questName ) == base )
					lvl = NameToInt( questLevels.GetValueAtAsName( 1, j ) );
			}
		}
		return lvl;
	}

	public function QuestTitle( q : CJournalQuest ) : string
	{
		return NPClean( GetLocStringById( q.GetTitleStringId() ) );
	}

	public function QuestTypeText( q : CJournalQuest ) : string
	{
		if( q.GetType() == MonsterHunt )	return "Contract";
		if( q.GetType() == TreasureHunt )	return "Treasure hunt";
		if( (int)q.GetType() == 0 )			return "Main";
		return "Side";
	}

	public function ObjectiveText() : string
	{
		var manager : CWitcherJournalManager;
		var tracked : CJournalQuest;
		var objs : array< SJournalQuestObjectiveData >;
		var i : int;
		var text : string;

		manager = theGame.GetJournalManager();
		tracked = manager.GetTrackedQuest();
		if( !tracked )
			return "No quest tracked";
		manager.GetTrackedQuestObjectivesData( objs );
		for( i = 0; i < objs.Size(); i += 1 )
		{
			if( objs[i].status == JS_Active && objs[i].objectiveEntry )
			{
				if( text != "" )
					text += "; ";
				text += NPClean( GetLocStringById( objs[i].objectiveEntry.GetTitleStringId() ) );
			}
		}
		return "Quest: " + QuestTitle( tracked ) + ". Objective: " + text;
	}

	public function QuestsText() : string
	{
		var manager : CWitcherJournalManager;
		var entries : array< CJournalBase >;
		var q, tracked : CJournalQuest;
		var i, lvl, diff : int;
		var text, line : string;

		manager = theGame.GetJournalManager();
		manager.GetActivatedOfType( 'CJournalQuest', entries );
		tracked = manager.GetTrackedQuest();
		questList.Clear();
		for( i = 0; i < entries.Size(); i += 1 )
		{
			q = (CJournalQuest)entries[i];
			if( !q || manager.GetEntryStatus( q ) != JS_Active )
				continue;
			questList.PushBack( q );
			line = "[" + IntToString( questList.Size() - 1 ) + "] " + QuestTitle( q ) + " (" + QuestTypeText( q );
			lvl = QuestLevel( q );
			if( lvl > 0 )
			{
				line += ", Lvl " + IntToString( lvl );
				diff = lvl - thePlayer.GetLevel();
				if( diff >= 10 )
					line += ", DEADLY for Geralt now";
				else if( diff >= 5 )
					line += ", hard for Geralt now";
			}
			line += ")";
			if( tracked && q.guid == tracked.guid )
				line += " [TRACKED]";
			if( questList.Size() <= 25 )
				text += "<br>" + line;
		}
		if( questList.Size() == 0 )
			return "No active quests";
		return "Quests (neuro_track(id), then neuro_follow_quest):" + text + "<br>" + ObjectiveText();
	}

	public function TrackQuest( n : int )
	{
		var manager : CWitcherJournalManager;

		if( n < 0 || n >= questList.Size() || !questList[n] )
		{
			Notify( "No quest " + IntToString( n ) + ": list them with neuro_quests first" );
			return;
		}
		manager = theGame.GetJournalManager();
		manager.SetTrackedQuest( questList[n] );
		lastQuestDist = 0;
		Notify( "Tracking " + QuestTitle( questList[n] ) + ". " + ObjectiveText() + ". neuro_follow_quest() walks there" );
	}

	public function FollowQuest()
	{
		var pos : Vector;
		var label : string;

		if( !FindHighlightedQuestPin( pos, label ) )
		{
			Notify( "The objective isn't on this map (or no quest is tracked): it may need fast travel or a boat. " + ObjectiveText() );
			return;
		}
		StartPathWalk( pos, 8.0, "quest objective" );	// objectives are areas, not points
		Notify( ObjectiveText() + ". " + FloatToStringPrec( VecDistance2D( thePlayer.GetWorldPosition(), pos ), 0 ) + " m " + Compass( pos ) );
	}

	public function Compass( pos : Vector ) : string
	{
		var toP : Vector;
		var h : float;

		toP = pos - thePlayer.GetWorldPosition();
		h = AngleNormalize180( VecHeading( toP ) );		// 0 = north, +90 = west
		if( h >= -22.5 && h < 22.5 )	return "north";
		if( h >= 22.5 && h < 67.5 )		return "north-west";
		if( h >= 67.5 && h < 112.5 )	return "west";
		if( h >= 112.5 && h < 157.5 )	return "south-west";
		if( h >= -67.5 && h < -22.5 )	return "north-east";
		if( h >= -112.5 && h < -67.5 )	return "east";
		if( h >= -157.5 && h < -112.5 )	return "south-east";
		return "south";
	}

	// Every 150 s while idle: if Geralt got no closer to the objective, say where it is.
	public function QuestTick()
	{
		var pos : Vector;
		var label : string;
		var d : float;

		if( Now() - lastReminder < 150.0 )
			return;
		lastReminder = Now();
		if( threatPending || GetCurrentStateName() != 'NeuroProbe_Idle' || theGame.IsDialogOrCutscenePlaying() || CurrentMenu() )
			return;
		if( !IsCiri() && GetWitcherPlayer().levelManager.GetPointsFree( ESkillPoint ) > 0 && Now() - lastPointsNudge > 600.0 )
		{
			lastPointsNudge = Now();
			Notify( "Reminder: " + SkillPointsText() + " neuro_skills() lists what Geralt can learn" );
		}
		if( !FindHighlightedQuestPin( pos, label ) )
		{
			lastQuestDist = 0;
			label = SideHint();
			if( label != "" )
				Notify( "Nothing tracked." + label + ". neuro_quests() lists main and side quests" );
			return;
		}
		StuckTick();
		d = VecDistance2D( thePlayer.GetWorldPosition(), pos );
		if( lastQuestDist > 0 && d > lastQuestDist - 25.0 && d > 15.0 )
			Notify( "Reminder: " + ObjectiveText() + ". " + FloatToStringPrec( d, 0 ) + " m " + Compass( pos ) + ". neuro_follow_quest() goes there." + SideHint() + ". neuro_quests() lists side quests and contracts too: the main story can wait" );
		lastQuestDist = d;
	}

	public function OnWalkFailed( goal : Vector )
	{
		var me : Vector;
		var sameSpot : bool;

		me = thePlayer.GetWorldPosition();
		if( failRepeat > 0 && VecDistance2D( goal, lastFailGoal ) < 5.0 )
			failRepeat += 1;
		else
			failRepeat = 1;
		sameSpot = failRepeat > 1 && VecDistance2D( me, lastFailPos ) < 3.0;
		lastFailGoal = goal;
		lastFailPos = me;
		lastWalkFailed = true;
		if( sameSpot )
			Notify( "Geralt keeps getting stuck at this spot: neuro_unstuck() wiggles free and retries, or pick another route" );
		else if( failRepeat >= 2 )
			Notify( "Can't reach " + walkLabel + " (" + IntToString( failRepeat ) + " tries). Try another way in, another objective, or neuro_unstuck()" );
	}

	// ----------------------------------------------------------- tutorials

	public function TutorialPopupRef() : CR4TutorialPopup
	{
		return (CR4TutorialPopup)theGame.GetGuiManager().GetPopup( 'TutorialPopup' );
	}

	public function TutorialOpen() : bool
	{
		var popup : CR4TutorialPopup;

		popup = TutorialPopupRef();
		return popup && popup.NeuroText() != "";
	}

	// Drop <img>/<font> tags (key icons, colours) so the text reads as words.
	public function StripTags( text : string ) : string
	{
		var t, rest : string;
		var a, b : int;

		t = text;
		a = StrFindFirst( t, "<" );
		while( a >= 0 )
		{
			rest = StrMid( t, a );
			b = StrFindFirst( rest, ">" );
			if( b < 0 )
				break;
			t = StrLeft( t, a ) + " " + StrMid( rest, b + 1 );
			a = StrFindFirst( t, "<" );
		}
		return t;
	}

	// From the popup hook: read the new tutorial to Neuro once.
	public function OnTutorialShown( text : string )
	{
		if( text == "" || text == lastTutorial )
			return;
		lastTutorial = text;
		Notify( "Tutorial: " + NPClean( StripTags( text ) ) + " (neuro_tutorial_continue() to go on)", true );
	}

	public function ContinueTutorial()
	{
		var popup : CR4TutorialPopup;

		popup = TutorialPopupRef();
		if( !popup || popup.NeuroText() == "" )
		{
			Notify( "No tutorial on screen" );
			return;
		}
		popup.NeuroContinue();
		Notify( "Tutorial closed" );
	}

	// ----------------------------------------------------------- on the way
	// While walking, every 3 s: lootable containers, unexplored places and enemies that haven't
	// noticed Geralt nearby, each announced once, so Neuro can detour (or ignore them).

	public function SideOfPos( p : Vector ) : string
	{
		var toP : Vector;
		toP = p - thePlayer.GetWorldPosition();
		return SideText( AngleDistance( VecHeading( toP ), thePlayer.GetHeading() ) );
	}

	public function ScoutTick()
	{
		var ents : array< CGameplayEntity >;
		var actors : array< CActor >;
		var pins : array< SCommonMapPinInstance >;
		var mgr : CCommonMapManager;
		var c : W3Container;
		var items : array< SItemUniqueId >;
		var cinv : CInventoryComponent;
		var npc : CNewNPC;
		var more, steal : int;
		var me : Vector;
		var i, k, n, herbs : int;
		var d : float;
		var text, line, nm : string;
		var seen : bool;

		if( Now() - lastScout < 10.0 )
			return;
		lastScout = Now();
		if( scouted.Size() > 300 )
			scouted.Clear();
		me = thePlayer.GetWorldPosition();

		// containers: at most 3 per notice, ones she can take freely first, named by their
		// first items (villages are full of barrels; a bare "Container" list was noise)
		FindGameplayEntitiesInRange( ents, thePlayer, 20.0, 40, '', 0, NULL, 'W3Container' );
		for( k = 0; k < 2; k += 1 )		// pass 0: free to take, pass 1: [Steal]
		{
			for( i = 0; i < ents.Size(); i += 1 )
			{
				c = (W3Container)ents[i];
				if( !c || scouted.Contains( (CGameplayEntity)c ) || c.disableLooting || c.IsEmpty() )
					continue;
				if( ( k == 0 ) == IsStealable( c ) )
					continue;
				items = VisibleItems( c );
				if( items.Size() == 0 )
					continue;
				scouted.PushBack( (CGameplayEntity)c );
				if( (W3Herb)c )
				{
					herbs += 1;
					continue;
				}
				if( n >= 3 )
				{
					more += 1;
					continue;
				}
				cinv = c.GetInventory();
				line = "[" + IntToString( IdOf( c ) ) + "] " + ContainerName( c ) + " " + FloatToStringPrec( VecDistance( me, c.GetWorldPosition() ), 0 ) + " m " + SideOfPos( c.GetWorldPosition() ) + ": " + NPClean( GetLocStringByKeyExt( cinv.GetItemLocalizedNameByUniqueID( items[0] ) ) );
				if( items.Size() > 1 )
					line += ", " + NPClean( GetLocStringByKeyExt( cinv.GetItemLocalizedNameByUniqueID( items[1] ) ) );
				if( items.Size() > 2 )
					line += " +" + IntToString( items.Size() - 2 );
				if( c.HasQuestItem() )
					line += " [Quest item]";
				if( k == 1 )
					line += " [Steal]";
				text += "<br>" + line;
				n += 1;
			}
		}
		if( more > 0 )
			text += "<br>+" + IntToString( more ) + " more containers (neuro_containers lists them)";

		actors = GetActorsInRange( thePlayer, 30.0, 40, '', true );
		for( i = 0; i < actors.Size() && n < 8; i += 1 )
		{
			if( actors[i] == thePlayer || !actors[i].IsAlive() || actors[i].GetAttitude( thePlayer ) != AIA_Hostile
				|| actors[i].IsInCombat() || scouted.Contains( (CGameplayEntity)actors[i] ) )
				continue;
			scouted.PushBack( (CGameplayEntity)actors[i] );
			line = "[" + IntToString( IdOf( actors[i] ) ) + "] " + NPClean( actors[i].GetDisplayName() ) + MonsterKind( actors[i] );
			npc = (CNewNPC)actors[i];
			if( npc )
				line += " Lvl " + IntToString( npc.GetLevel() );
			line += ", " + FloatToStringPrec( VecDistance2D( me, actors[i].GetWorldPosition() ), 0 ) + " m " + SideOf( actors[i] ) + ", hasn't noticed Geralt";
			if( npc && npc.GetLevel() - thePlayer.GetLevel() >= 5 )
				line += " (much stronger)";
			text += "<br>" + line;
			n += 1;
		}

		mgr = theGame.GetCommonMapManager();
		pins = mgr.GetMapPinInstances( theGame.GetWorld().GetDepotPath() );
		for( i = 0; i < pins.Size() && n < 10; i += 1 )
		{
			if( pins[i].isDisabled || !pins[i].isKnown || pins[i].isDiscovered )
				continue;
			d = VecDistance2D( me, pins[i].position );
			if( d > 60.0 || VecDistance2D( pins[i].position, walkTarget ) < 5.0 )
				continue;
			seen = false;
			for( k = 0; k < scoutedPins.Size(); k += 1 )
				if( VecDistance2D( scoutedPins[k], pins[i].position ) < 1.0 )
					seen = true;
			if( seen )
				continue;
			scoutedPins.PushBack( pins[i].position );
			nm = PlaceLabel( pins[i].type );
			// no p number: neuro_places rebuilds that list, so a number given here could point elsewhere later
			text += "<br>" + NPClean( nm ) + " " + FloatToStringPrec( d, 0 ) + " m " + SideOfPos( pins[i].position ) + " [Undiscovered]";
			n += 1;
		}

		if( herbs > 0 && text != "" )
			text += "<br>" + IntToString( herbs ) + " herb(s) to pick nearby";
		if( text != "" )
			Notify( "On the way:" + text + "<br>Detour with neuro_loot(id) / neuro_attack(id) / neuro_places() then neuro_go(p), or keep walking", false, 'scout' );
	}

	// ----------------------------------------------------------- map, waypoints, fast travel

	public function UserArea() : name
	{
		var mgr : CCommonMapManager;
		mgr = theGame.GetCommonMapManager();
		return mgr.GetAreaFromWorldPath( theGame.GetWorld().GetDepotPath(), true );
	}

	public function DirText( p : Vector ) : string
	{
		return FloatToStringPrec( VecDistance2D( thePlayer.GetWorldPosition(), p ), 0 ) + " m " + Compass( p );
	}

	// north, north-east, ... -> world heading (0 = north, +90 = west)
	public function HeadingOf( dir : name, out h : float ) : bool
	{
		switch( dir )
		{
			case 'north':		h = 0;		return true;
			case 'northwest':	h = 45;		return true;
			case 'west':		h = 90;		return true;
			case 'southwest':	h = 135;	return true;
			case 'south':		h = 180;	return true;
			case 'southeast':	h = -135;	return true;
			case 'east':		h = -90;	return true;
			case 'northeast':	h = -45;	return true;
		}
		return false;
	}

	public function WaypointsText() : string
	{
		var mgr : CCommonMapManager;
		var i, n, id, pinType : int;
		var area, here : name;
		var x, y : float;
		var p, me : Vector;
		var text : string;

		mgr = theGame.GetCommonMapManager();
		here = UserArea();
		me = thePlayer.GetWorldPosition();
		wpPos.Clear();
		n = mgr.GetUserMapPinCount();
		for( i = 0; i < n; i += 1 )
		{
			mgr.GetUserMapPinByIndex( i, id, area, x, y, pinType );
			if( area != here )
				continue;
			p.X = x;
			p.Y = y;
			p.Z = me.Z;
			wpPos.PushBack( p );
			text += "<br>[w" + IntToString( wpPos.Size() - 1 ) + "] waypoint " + DirText( p );
		}
		if( text == "" )
			return "No waypoints on the map";
		return "Waypoints (neuro_go_waypoint(n)):" + text;
	}

	// Same call the map uses when you place a marker: shows on the map and the minimap.
	public function PlaceWaypoint( pos : Vector, label : string )
	{
		var mgr : CCommonMapManager;
		var addId, removeId : int;
		var p : Vector;
		var placed : bool;

		mgr = theGame.GetCommonMapManager();
		p = pos;
		p.Z = 0;
		placed = mgr.ToggleUserMapPin( UserArea(), p, 0, false, true, addId, removeId );
		if( !placed )
			Notify( "Couldn't place a waypoint there (outside the map, or too many waypoints)" );
		else if( removeId != 0 && addId == 0 )
			Notify( "Removed the waypoint at " + label );
		else
			Notify( "Waypoint set at " + label + ", " + DirText( pos ) + " (the map holds one waypoint; a new one replaces it). neuro_go_waypoint(0) walks there" );
	}

	public function WaypointAtPlace( n : int )
	{
		if( n < 0 || n >= placePos.Size() )
		{
			Notify( "No place p" + IntToString( n ) + ": list them with neuro_places or neuro_map" );
			return;
		}
		PlaceWaypoint( placePos[n], placeName[n] );
	}

	public function WaypointToward( metres : float, dir : name )
	{
		var h : float;
		var p : Vector;
		var known : bool;

		known = HeadingOf( dir, h );
		if( !known )
		{
			Notify( "Direction must be north, northeast, east, southeast, south, southwest, west or northwest" );
			return;
		}
		p = thePlayer.GetWorldPosition() + VecFromHeading( h ) * metres;
		PlaceWaypoint( p, FloatToStringPrec( metres, 0 ) + " m " + NameToString( dir ) );
	}

	public function RemoveWaypoint( n : int )
	{
		if( n < 0 || n >= wpPos.Size() )
		{
			Notify( "No waypoint w" + IntToString( n ) + ". " + WaypointsText() );
			return;
		}
		PlaceWaypoint( wpPos[n], "w" + IntToString( n ) );		// toggling the same spot removes it
	}

	public function GoWaypoint( n : int )
	{
		WaypointsText();
		if( n < 0 || n >= wpPos.Size() )
		{
			Notify( "No waypoint w" + IntToString( n ) + ". " + WaypointsText() );
			return;
		}
		StartPathWalk( wpPos[n], 3.0, "waypoint w" + IntToString( n ) );
	}

	public function SignpostsText() : string
	{
		var mgr : CCommonMapManager;
		var pins : array< SCommonMapPinInstance >;
		var i, hidden : int;
		var nm, text : string;
		var at : W3FastTravelEntity;

		mgr = theGame.GetCommonMapManager();
		pins = mgr.GetMapPinInstances( theGame.GetWorld().GetDepotPath() );
		ftTags.Clear();
		ftPos.Clear();
		ftOk.Clear();
		for( i = 0; i < pins.Size(); i += 1 )
		{
			// signposts report isKnown = false even when discovered: go by either flag
			if( ( pins[i].type != 'RoadSign' && pins[i].type != 'Harbor' ) || pins[i].isDisabled || !( pins[i].isKnown || pins[i].isDiscovered ) )
				continue;
			if( !pins[i].isDiscovered )
			{
				hidden += 1;		// can't travel there yet: counted, not listed
				continue;
			}
			ftTags.PushBack( pins[i].tag );
			ftPos.PushBack( pins[i].position );
			ftOk.PushBack( pins[i].isDiscovered );
			// the map names signposts by their tag
			nm = GetLocStringByKeyExt( StrLower( "map_location_" + NameToString( pins[i].tag ) ) );
			if( nm == "" )
				nm = PlaceLabel( pins[i].type );
			text += "<br>[ft" + IntToString( ftTags.Size() - 1 ) + "] " + NPClean( nm ) + " " + DirText( pins[i].position );
		}
		if( hidden > 0 )
			text += "<br>(" + IntToString( hidden ) + " more on the map, not discovered yet: walk to one once to unlock it)";
		if( text == "" )
			return "No signposts discovered in this region yet";
		at = SignpostHere();
		if( at )
			text += "<br>Geralt is at a signpost: neuro_fast_travel(n) goes now";
		else
			text += "<br>Fast travel starts at a signpost: neuro_fast_travel(n) walks to the nearest one first";
		return "Signposts:" + text;
	}

	public function SignpostHere() : W3FastTravelEntity
	{
		var ents : array< CGameplayEntity >;

		FindGameplayEntitiesInRange( ents, thePlayer, 6.0, 5, '', 0, NULL, 'W3FastTravelEntity' );
		if( ents.Size() == 0 )
			return NULL;
		return (W3FastTravelEntity)ents[0];
	}

	public function FastTravel( n : int )
	{
		var i, best : int;
		var d, bestD : float;

		SignpostsText();	// rebuild: the last list may be from another region (same order within one)
		if( n < 0 || n >= ftTags.Size() )
		{
			Notify( "No signpost ft" + IntToString( n ) + ". " + SignpostsText() );
			return;
		}
		if( !ftOk[n] )
		{
			Notify( "Can't travel to ft" + IntToString( n ) + ": that signpost isn't discovered yet" );
			return;
		}
		if( thePlayer.IsInCombat() )
		{
			Notify( "Can't fast travel during a fight: deal with the enemies or retreat first. " + EnemiesText( 30.0 ) );
			return;
		}
		if( !thePlayer.IsActionAllowed( EIAB_FastTravel ) )
		{
			Notify( "Can't fast travel right now: the story blocks it here" );
			return;
		}
		if( SignpostHere() )
		{
			DoFastTravel( ftTags[n] );
			return;
		}
		// walk to the nearest discovered signpost first, then travel (the game's rule)
		best = -1;
		bestD = 100000.0;
		for( i = 0; i < ftTags.Size(); i += 1 )
		{
			d = VecDistance2D( thePlayer.GetWorldPosition(), ftPos[i] );
			if( ftOk[i] && d < bestD )
			{
				best = i;
				bestD = d;
			}
		}
		if( best < 0 )
		{
			Notify( "No discovered signpost to start from" );
			return;
		}
		if( best == n )
		{
			StartPathWalk( ftPos[n], 4.0, "signpost" );
			return;
		}
		StartPathWalk( ftPos[best], 4.0, "signpost" );
		ftPending = ftTags[n];
		Notify( "Walking to the nearest signpost first (" + DirText( ftPos[best] ) + "), then travelling" );
	}

	// The map menu's own fast-travel steps, without the menu.
	public function DoFastTravel( tag : name )
	{
		var mgr : CCommonMapManager;
		var area : name;
		var here : W3FastTravelEntity;

		ftPending = '';
		here = SignpostHere();
		if( here && here.entityName == tag )
		{
			Notify( "Geralt is already at that signpost" );
			return;
		}
		mgr = theGame.GetCommonMapManager();
		area = UserArea();
		mgr.UseMapPin( tag, true );
		mgr.SetDesiredFastTravelPoint( tag, area );
		mgr.PerformLocalFastTravelTeleport( tag );
		theGame.SetGameTime( theGame.GetGameTime() + GameTimeCreate( 0, RoundF( RandF() * 4 ), RoundF( RandF() * 60 ), 0 ), true );
		mgr.OnFastTravelInitiated( tag, area );
		Notify( "Fast travelled. It's now " + IntToString( GameTimeHours( theGame.GetGameTime() ) ) + ":00" );
	}

	public function MapText( range : float ) : string
	{
		var pos : Vector;
		var label, text : string;

		text = "Map: " + ObjectiveText();
		if( FindHighlightedQuestPin( pos, label ) )
			text += " (" + DirText( pos ) + ")";
		text += "<br>Places (neuro_go(p), neuro_waypoint(p)):<br>" + ListPlaces( range );
		text += "<br>" + WaypointsText();
		return text;
	}

	// ----------------------------------------------------------- unstuck, meditation

	public function Jump()
	{
		var p : CR4Player;
		p = thePlayer;
		p.substateManager.QueueStateExternal( 'Jump' );
	}

	public function Unstuck()
	{
		var resume : bool;

		resume = lastWalkFailed;
		StopAll( false );
		lastWalkFailed = resume;
		GotoState( 'NeuroProbe_Unstuck' );
	}

	public function NightHint() : string
	{
		var h : int;

		h = GameTimeHours( theGame.GetGameTime() );
		if( h >= 21 || h < 7 )
			return " (it's " + IntToString( h ) + ":00 at night: shops close and people sleep; neuro_meditate() waits until morning)";
		return "";
	}

	// hours 0 = until 8:00. Same restore as the meditation menu: potions/bombs refill,
	// toxicity and adrenaline drain, HP refills (not on the hardest difficulties).
	public function MeditateHours( hours : int )
	{
		var w : W3PlayerWitcher;
		var h : int;

		w = GetWitcherPlayer();
		if( thePlayer.IsInCombat() || !w.CanMeditate() )
		{
			Notify( "Geralt can't meditate here (fighting, swimming, or enemies around)" );
			return;
		}
		h = hours;
		if( h <= 0 )
		{
			h = 8 - GameTimeHours( theGame.GetGameTime() );
			if( h <= 0 )
				h += 24;
		}
		if( h > 24 )
			h = 24;
		Acted();
		StopAll( false );
		theGame.SetGameTime( theGame.GetGameTime() + GameTimeCreate( 0, h, 0, 0 ), true );
		w.MeditationRestoring( 0 );
		Notify( "Meditated " + IntToString( h ) + " h, it's now " + IntToString( GameTimeHours( theGame.GetGameTime() ) ) + ":00. Potions and bombs refilled, toxicity cleared. Geralt HP " + Pct( thePlayer.GetStatPercents( BCS_Vitality ) ) );
	}

	// ----------------------------------------------------------- bestiary

	// The unlocked bestiary page for a monster name: exact title first, else the longest title
	// inside the name ("Alpha Wolf" -> "Wolf"), else a title that contains the name.
	public function EntryForName( text : string ) : CJournalCreature
	{
		var manager : CWitcherJournalManager;
		var entries : array< CJournalBase >;
		var c, best, partial : CJournalCreature;
		var i, bestLen : int;
		var target, title : string;

		target = StrLower( text );
		if( StrLen( target ) < 3 )
			return NULL;
		manager = theGame.GetJournalManager();
		manager.GetActivatedOfType( 'CJournalCreature', entries );
		for( i = 0; i < entries.Size(); i += 1 )
		{
			c = (CJournalCreature)entries[i];
			if( !c || manager.GetEntryStatus( c ) != JS_Active )
				continue;
			title = StrLower( GetLocStringById( c.GetNameStringId() ) );
			if( title == "" )
				continue;
			if( title == target )
				return c;
			if( StrFindFirst( target, title ) >= 0 && StrLen( title ) > bestLen )
			{
				best = c;
				bestLen = StrLen( title );
			}
			else if( !partial && StrFindFirst( title, target ) >= 0 )
				partial = c;
		}
		if( best )
			return best;
		return partial;
	}

	public function EntryTitle( c : CJournalCreature ) : string
	{
		return NPClean( GetLocStringById( c.GetNameStringId() ) );
	}

	// What the page says (only the parts Geralt has unlocked, like the menu) plus what works on it.
	public function BestiaryTips( c : CJournalCreature ) : string
	{
		var manager : CWitcherJournalManager;
		var group, tmp : CJournalCreatureDescriptionGroup;
		var desc : CJournalCreatureDescriptionEntry;
		var inv : CInventoryComponent;
		var items : array< name >;
		var i : int;
		var text, useful, loc : string;

		manager = theGame.GetJournalManager();
		inv = thePlayer.GetInventory();
		items = c.GetItemsUsedAgainstCreature();
		for( i = 0; i < items.Size(); i += 1 )
		{
			loc = GetLocStringByKeyExt( inv.GetItemLocalizedNameByName( items[i] ) );
			if( loc == "" )
				loc = NameToString( items[i] );	// signs come through by name (Igni, Yrden...)
			if( useful != "" )
				useful += ", ";
			useful += loc;
		}
		for( i = 0; i < c.GetNumChildren(); i += 1 )
		{
			tmp = (CJournalCreatureDescriptionGroup)c.GetChild( i );
			if( tmp )
			{
				group = tmp;
				break;
			}
		}
		if( group )
		{
			for( i = 0; i < group.GetNumChildren(); i += 1 )
			{
				desc = (CJournalCreatureDescriptionEntry)group.GetChild( i );
				if( desc && manager.GetEntryStatus( desc ) == JS_Active )
					text += GetLocStringById( desc.GetDescriptionStringId() ) + " ";
			}
		}
		text = StrReplaceAll( text, "<br>", " " );
		text = StrReplaceAll( StrReplaceAll( text, "<i>", "" ), "</i>", "" );
		if( StrLen( text ) > 1500 )
			text = StrLeft( text, 1500 ) + "...";
		if( useful == "" )
			useful = "nothing listed";
		return "Bestiary: " + EntryTitle( c ) + ". Works well against it: " + useful + ". " + NPClean( text );
	}

	// Opens the bestiary on this page, the way the HUD's journal-update popup does.
	public function OpenBestiary( c : CJournalCreature ) : bool
	{
		var manager : CWitcherJournalManager;
		var group : CJournalCreatureGroup;
		var gui : CR4GuiManager;
		var uiData : SUISavedData;

		if( !thePlayer.IsActionAllowed( EIAB_OpenGlossary ) )
			return false;
		manager = theGame.GetJournalManager();
		group = (CJournalCreatureGroup)manager.GetEntryByGuid( c.GetLinkedParentGUID() );
		if( group && !IsCiri() )
			GetWitcherPlayer().AddExpandedBestiaryCategory( group.GetUniqueScriptTag() );
		gui = theGame.GetGuiManager();
		uiData = gui.GetUISavedData( 'GlossaryBestiaryMenu' );
		gui.UpdateUISavedData( 'GlossaryBestiaryMenu', uiData.openedCategories, c.GetUniqueScriptTag(), uiData.selectedModule );
		uiData = gui.GetUISavedData( 'GlossaryParent' );
		gui.UpdateUISavedData( 'GlossaryParent', uiData.openedCategories, 'GlossaryBestiaryMenu', uiData.selectedModule );
		theGame.RequestMenuWithBackground( 'GlossaryBestiaryMenu', 'CommonMenu' );
		return true;
	}

	// neuro_bestiary("Drowner"); empty: whatever beat Geralt last, else the enemy she's fighting.
	public function Bestiary( text : string )
	{
		var c : CJournalCreature;
		var foe : CActor;
		var i : int;
		var what : string;

		what = text;
		if( what == "" )
		{
			for( i = 0; i < defeatNames.Size() && !c; i += 1 )
			{
				c = EntryForName( defeatNames[i] );
				what = defeatNames[i];
			}
			if( !c )
			{
				foe = fightTarget;
				if( !foe )
					foe = NearestAttacker( 30.0, NULL );
				if( foe )
				{
					what = NPClean( foe.GetDisplayName() );
					c = EntryForName( what );
				}
			}
		}
		else
			c = EntryForName( what );

		if( !c )
		{
			if( what == "" )
				Notify( "bestiary: name a monster, e.g. neuro_bestiary(Drowner)" );
			else
				Notify( "No bestiary page for " + what + " yet: pages unlock by killing one or reading about it in books" );
			return;
		}
		Notify( BestiaryTips( c ) );
		if( !OpenBestiary( c ) )
			Notify( "Can't open the bestiary right now (finish the fight first)" );
	}

	public function DefeatList() : string
	{
		var i : int;
		var text : string;

		for( i = 0; i < defeatNames.Size(); i += 1 )
		{
			if( i > 0 )
				text += ", ";
			text += defeatNames[i];
		}
		return text;
	}

	public function BestiaryHint() : string
	{
		var i : int;

		for( i = 0; i < defeatNames.Size(); i += 1 )
		{
			if( EntryForName( defeatNames[i] ) )
				return "The bestiary has tips on " + defeatNames[i] + ": neuro_bestiary() opens its page.";
		}
		return "None of them are in the bestiary yet (killing one or reading monster books unlocks pages). Try other signs, oils or bombs.";
	}

	// From the damage hook when a hit kills Geralt: remember the killer and the enemies around.
	public function OnGeraltDied( killer : CGameplayEntity )
	{
		var actors : array< CActor >;
		var a : CActor;
		var i : int;
		var label : string;

		if( defeatNoted )
			return;
		defeatNoted = true;
		CountPlaceDeath();
		defeatNames.Clear();
		a = (CActor)killer;
		if( a && a != thePlayer )
			defeatNames.PushBack( NPClean( a.GetDisplayName() ) );
		actors = GetActorsInRange( thePlayer, 30.0, 40, '', true );
		for( i = 0; i < actors.Size(); i += 1 )
		{
			if( actors[i] == thePlayer || !actors[i].IsAlive() || actors[i].GetAttitude( thePlayer ) != AIA_Hostile )
				continue;
			label = NPClean( actors[i].GetDisplayName() );
			if( !defeatNames.Contains( label ) )
				defeatNames.PushBack( label );
		}
		Acted();
		StopAll( false );
		if( defeatNames.Size() == 0 )
		{
			Notify( "Geralt died (no enemy around: a fall, drowning or the surroundings)." + PlaceDeathText() + " The game continues from the last checkpoint in 20 s, or now with neuro_continue()" );
			return;
		}
		if( defeatNames[0] == lastDefeatKey && Now() - lastDefeatTime < 1800.0 )
			defeatStreak += 1;
		else
			defeatStreak = 1;
		lastDefeatKey = defeatNames[0];
		lastDefeatTime = Now();
		defeatNudge = true;
		Notify( "Geralt was defeated by " + DefeatList() + ". " + DefeatAdvice() + PlaceDeathText() + " The game continues from the last checkpoint in 20 s, or now with neuro_continue()" );
	}

	// Neuro did something: normal time again.
	public function Acted()
	{
		EndWindup();
		EndThreat();
	}

	public function EndThreat()
	{
		if( threatPending )
		{
			threatPending = false;
			theGame.RemoveTimeScale( 'NeuroProbeThreat' );
		}
	}

	// Nearest enemy going after Geralt, else the nearest hostile; skips 'exclude'.
	public function NearestAttacker( range : float, exclude : CActor ) : CActor
	{
		var actors : array< CActor >;
		var i : int;
		var d, bestD : float;
		var best : CActor;

		actors = GetActorsInRange( thePlayer, range, 40, '', true );
		bestD = 100000.0;
		for( i = 0; i < actors.Size(); i += 1 )
		{
			if( actors[i] == thePlayer || actors[i] == exclude || !actors[i].IsAlive() || actors[i].GetAttitude( thePlayer ) != AIA_Hostile )
				continue;
			d = VecDistance2D( thePlayer.GetWorldPosition(), actors[i].GetWorldPosition() );
			if( actors[i].GetTarget() != thePlayer )
				d += 1000.0;
			if( d < bestD )
			{
				bestD = d;
				best = actors[i];
			}
		}
		return best;
	}

	public function StrengthHint( a : CActor ) : string
	{
		var npc : CNewNPC;
		var diff : int;

		npc = (CNewNPC)a;
		if( !npc )
			return "";
		diff = npc.GetLevel() - thePlayer.GetLevel();
		if( diff >= 5 )
			return "<br>" + Label( a ) + " is Lvl " + IntToString( npc.GetLevel() ) + ", much stronger than Geralt (Lvl " + IntToString( thePlayer.GetLevel() ) + "): running may be wise.";
		return "";
	}

	// Skyrim-style: when a fight starts, hold time and let Neuro decide. Chat sees the same frozen
	// screen. Any combat command also counts as the answer. False if there is nobody to fight.
	public function ThreatPrompt() : bool
	{
		threatFirst = NearestAttacker( 30.0, NULL );
		if( !threatFirst )
			return false;
		EndWindup();
		// a walk in progress: keep where it was going, so one command continues it after the fight
		if( GetCurrentStateName() == 'NeuroProbe_Walk' )
		{
			hasResume = true;
			resumeTarget = walkTarget;
			resumeRange = walkRange;
			resumeLabel = walkLabel;
			resumeEntity = walkEntity;
			resumeTalk = talkTarget;
			resumeLoot = lootTarget;
			if( walkEntity )
				resumeTarget = walkEntity.GetWorldPosition();
			failReason = "interrupted_combat";
			Notify( "Walk to " + walkLabel + " interrupted by a fight, " + FloatToStringPrec( VecDistance2D( thePlayer.GetWorldPosition(), resumeTarget ), 0 ) + " m left (" + FloatToStringPrec( resumeTarget.X, 0 ) + ", " + FloatToStringPrec( resumeTarget.Y, 0 ) + ", " + FloatToStringPrec( resumeTarget.Z, 0 ) + "): neuro_resume_walk() continues it after the fight" );
		}
		threatPending = true;
		threatSince = WallNow();
		theGame.SetTimeScale( 0.02, 'NeuroProbeThreat', theGame.GetTimescalePriority( ETS_RadialMenu ), false, true );
		Notify( "Enemies! Time is held. Choose (neuro_threat(n)):<br>1: Fight " + Label( threatFirst ) + "<br>2: Run away<br>3: Ignore them" + StrengthHint( threatFirst ) + LoopHint( threatFirst ) + "<br>" + EnemiesText( 30.0 ) );
		return true;
	}

	public function ChooseThreat( n : int )
	{
		var first : CActor;

		if( !threatPending )
		{
			Notify( "threat: no choice open right now" );
			return;
		}
		first = threatFirst;
		EndThreat();
		if( n == 1 && ( !first || !first.IsAlive() ) )
			first = NearestAttacker( 30.0, NULL );
		if( n == 1 && first && first.IsAlive() )
		{
			runStreak = 0;
			Attack( IdOf( first ), false );
		}
		else if( n == 2 )
			Retreat();
		else
		{
			runStreak = 0;
			Notify( "Ignoring them" );
		}
	}

	// Route 20 m away from the middle of the enemies (partial routes allowed), ends any attack.
	public function Retreat()
	{
		var actors : array< CActor >;
		var i, n : int;
		var me, centre, away, goal : Vector;
		var msg : string;

		Acted();
		me = thePlayer.GetWorldPosition();
		actors = GetActorsInRange( thePlayer, 25.0, 40, '', true );
		for( i = 0; i < actors.Size(); i += 1 )
		{
			if( actors[i] == thePlayer || !actors[i].IsAlive() || actors[i].GetAttitude( thePlayer ) != AIA_Hostile )
				continue;
			centre = centre + actors[i].GetWorldPosition();
			n += 1;
		}
		if( n == 0 )
		{
			Notify( "retreat: no enemies around" );
			return;
		}
		centre = centre * ( 1.0 / (float)n );
		away = me - centre;
		away.Z = 0;
		if( VecLength2D( away ) < 0.5 )
			away = VecFromHeading( thePlayer.GetHeading() + 180.0 );
		goal = me + VecNormalize2D( away ) * 20.0;

		runStreak += 1;
		msg = "Retreating from " + IntToString( n ) + " enemies";
		if( runStreak >= 3 )
			msg += " (" + IntToString( runStreak ) + " fights in a row run from: Geralt won't get far always running)";
		StartPathWalk( goal, 4.0, "away from enemies" );
		Notify( msg );
	}

	// The nearest beehive within 20 m (standing, hanging or fallen): the swarm comes from it whether
	// Geralt looted it, walked under it or shot it down.
	public function NearestHive( out pos : Vector ) : bool
	{
		var ents : array< CGameplayEntity >;
		var hang : CBeehiveEntity;
		var stand : W3BeehiveStandingEntity;
		var i : int;
		var d, best : float;
		var found : bool;

		FindGameplayEntitiesInRange( ents, thePlayer, 20.0, 50, '', 0, NULL, 'W3Container' );
		best = 1000.0;
		for( i = 0; i < ents.Size(); i += 1 )
		{
			hang = (CBeehiveEntity)ents[i];
			stand = (W3BeehiveStandingEntity)ents[i];
			if( !hang && !stand )
				continue;
			d = VecDistance( thePlayer.GetWorldPosition(), ents[i].GetWorldPosition() );
			if( d < best )
			{
				best = d;
				pos = ents[i].GetWorldPosition();
				found = true;
			}
		}
		return found;
	}

	// Run 25 m away from the nearest beehive while the bee swarm is on Geralt (no hive in sight:
	// straight back the way he faces).
	public function EscapeHazard()
	{
		var me, away, goal, hive : Vector;

		if( !thePlayer.HasBuff( EET_Swarm ) )
		{
			Notify( "escape_hazard: no bee swarm is active" );
			return;
		}
		me = thePlayer.GetWorldPosition();
		if( NearestHive( hive ) )
			away = me - hive;
		else
			away = VecFromHeading( thePlayer.GetHeading() + 180.0 );
		away.Z = 0;
		if( VecLength2D( away ) < 0.5 )
			away = VecFromHeading( thePlayer.GetHeading() + 180.0 );
		goal = me + VecNormalize2D( away ) * 25.0;
		Acted();
		StartPathWalk( goal, 4.0, "away from the bee swarm" );
		Notify( "Escaping the bee swarm by routing away from the hive" );
	}

	public function SetWindupSlowmo( scale : float )
	{
		windupOff = scale <= 0 || scale >= 1.0;
		windupScale = scale;
		if( windupOff )
			Notify( "Wind-up slow-mo off" );
		else
			Notify( "Wind-up slow-mo " + FloatToStringPrec( scale, 2 ) );
	}

	// ----------------------------------------------------------- talking

	// Walk up to NPC <id> and start talking, the way pressing the Talk key does.
	public function TalkTo( id : int )
	{
		var npc : CNewNPC;

		if( id < 0 || id >= known.Size() || !known[id] )
		{
			Notify( "talk: unknown id " + IntToString( id ) + ", list nearby first" );
			return;
		}
		npc = (CNewNPC)known[id];
		if( !npc )
		{
			Notify( "talk: " + IntToString( id ) + " isn't a person" );
			return;
		}
		if( VecDistance2D( thePlayer.GetWorldPosition(), npc.GetWorldPosition() ) <= 2.5 )
			StartTalk( npc );
		else
		{
			StartPathWalk( npc.GetWorldPosition(), 2.0, NPClean( npc.GetDisplayName() ) );
			walkEntity = npc;
			talkTarget = npc;
		}
	}

	// The game shows a Talk prompt for this NPC right now. CanStartTalk() says no for people in a
	// work scene (Elsa behind the bar) even while the game itself offers to talk to them.
	public function TalkOffered( npc : CNewNPC ) : bool
	{
		var ic : CInteractionComponent;

		ic = theGame.GetInteractionsManager().GetActiveInteraction();
		return ic && ic.GetEntity() == npc && ic.GetActionName() == "Talk";
	}

	// The Talk interaction runs npc.OnInteraction( "Talk", player ): it plays the NPC's
	// dialogue, or a greeting voice line when they have nothing to say.
	public function StartTalk( npc : CNewNPC )
	{
		talkTarget = NULL;
		if( !npc || !npc.IsAlive() )
			Notify( "talk: they're gone" );
		else if( VecDistance2D( thePlayer.GetWorldPosition(), npc.GetWorldPosition() ) > 4.0 )
			Notify( "talk: couldn't get close enough to " + NPClean( npc.GetDisplayName() ) );
		else if( !npc.CanStartTalk() && !TalkOffered( npc ) )
		{
			if( npc.IsAtWork() )
				Notify( "talk: " + NPClean( npc.GetDisplayName() ) + " is busy working" );
			else
				Notify( "talk: " + NPClean( npc.GetDisplayName() ) + " won't talk right now" + NightHint() );
		}
		else if( !thePlayer.CanStartTalk() )
			Notify( "talk: Geralt can't talk right now (in combat or busy)" );
		else
		{
			Notify( "Talking to " + NPClean( npc.GetDisplayName() ) );
			npc.OnInteraction( "Talk", thePlayer );
		}
	}

	// Dialogue option icons, in words.
	public function ChoiceIcon( icon : EDialogActionIcon ) : string
	{
		switch( icon )
		{
			case DialogAction_SHOPPING:			return " [Shop]";
			case DialogAction_SMITH:			return " [Blacksmith]";
			case DialogAction_ARMORER:			return " [Armorer]";
			case DialogAction_CRAFTING:			return " [Crafting]";
			case DialogAction_RUNESMITH:		return " [Runes]";
			case DialogAction_GAME_CARDS:		return " [Gwent]";
			case DialogAction_GAME_FIGHT:		return " [Fist fight]";
			case DialogAction_GAME_WRESTLE:		return " [Wrestle]";
			case DialogAction_GAME_DICES:		return " [Dice poker]";
			case DialogAction_GAME_DRINK:		return " [Drinking]";
			case DialogAction_GAME_DAGGER:		return " [Knife game]";
			case DialogAction_BET:				return " [Bet]";
			case DialogAction_BRIBE:			return " [Bribe]";
			case DialogAction_PERSUASION:		return " [Persuade]";
			case DialogAction_AXII:				return " [Axii: mind trick]";
			case DialogAction_GIFT:				return " [Gift]";
			case DialogAction_MONSTERCONTRACT:	return " [Contract]";
			case DialogAction_FAST_TRAVEL:		return " [Travel]";
			case DialogAction_HAIRCUT:			return " [Haircut]";
			case DialogAction_SHAVING:			return " [Shave]";
			case DialogAction_STORAGE:			return " [Storage]";
			case DialogAction_TEACHER:			return " [Training]";
			case DialogAction_AUCTION:			return " [Auction]";
			case DialogAction_HOUSE:			return " [House]";
			case DialogAction_GETBACK:			return " [Back]";
			case DialogAction_EXIT:				return " [Leave]";
		}
		return "";
	}

	public function ChoicesText() : string
	{
		var i : int;
		var text : string;

		if( choiceTexts.Size() == 0 )
			return "No dialogue choices on screen";
		text = "Choose (neuro_choose(n)):";
		for( i = 0; i < choiceTexts.Size(); i += 1 )
			text += "<br>" + choiceTexts[i];
		return text;
	}

	// ----------------------------------------------------------- test 5: slow-mo

	public function SetSlowMo( scale : float )
	{
		if( scale <= 0.0 || scale >= 0.999 )
		{
			theGame.RemoveTimeScale( 'NeuroProbeSlowMo' );
		}
		else
		{
			theGame.SetTimeScale( scale, 'NeuroProbeSlowMo', theGame.GetTimescalePriority( ETS_RadialMenu ), false, true );
		}
		NPLog( "slowmo", "requested=" + NPF( scale ) + ";now=" + NPF( theGame.GetTimeScale() ) );
	}

	public function StartClockTest()
	{
		GotoState( 'NeuroProbe_Clock' );
	}
}

// =============================================================================
// States (latent code must run inside an entry function)
// =============================================================================

state NeuroProbe_Idle in CNeuroProbe
{
	event OnEnterState( prevStateName : name )
	{
		super.OnEnterState( prevStateName );
	}
}

// Route A: the actor's own latent move, as vanilla does in witcherBed.ws and
// approachInteraction.ws.
state NeuroProbe_Walk in CNeuroProbe
{
	event OnEnterState( prevStateName : name )
	{
		super.OnEnterState( prevStateName );
		WalkEntry();
	}

	entry function WalkEntry()
	{
		var t0, dist : float;
		var ok : bool;
		var goal, snapped : Vector;
		var npc : CNewNPC;
		var nextClue : W3MonsterClue;
		var steps, climbs : int;
		var me : Vector;
		var climbed : bool;

		goal = parent.walkTarget;
		parent.ForgetOldStuckSpots();
		dist = VecDistance( thePlayer.GetWorldPosition(), goal );
		parent.NPLog( "walk_start", "mode=latent;target=" + NPClean( parent.walkLabel ) + ";dist=" + NPF( dist ) );
		parent.Notify( "Walking " + FloatToStringPrec( dist, 0 ) + " m to " + parent.walkLabel + parent.RideHint( dist ) );

		t0 = parent.Now();
		if( parent.planOnly )
		{
			parent.planOnly = false;
			PlanReport( goal, parent.walkRange );
			parent.GotoState( 'NeuroProbe_Idle' );
			return;
		}
		parent.steerCancelled = false;
		parent.swimWarned = false;
		parent.failReason = "";
		parent.routeSource = "direct";
		guideFails.Clear();
		guideWhy = "";
		escaped = false;
		doorTried = false;
		WatchdogReset();
		// callers set walkEntity / lootTarget / walkStyle right after starting the walk
		SleepOneFrame();
		if( parent.walkRange > 0 && !parent.walkEntity && !parent.lootTarget && !parent.talkTarget
			&& !parent.fightTarget && !parent.stashTarget && parent.walkStyle != 3 )
		{
			// map pins sit inside props, on posts, under water: aim for the nearest walkable spot
			snapped = parent.SnapToWalkable( goal );
			if( VecDistance2D( snapped, goal ) > 1.0 )
			{
				parent.Notify( "That exact spot isn't walkable: going to the nearest walkable point, " + FloatToStringPrec( VecDistance2D( snapped, goal ), 0 ) + " m from it" );
				goal = snapped;
			}
		}
		// long trips: the guide route (via PathWalk, in hops) covers any length; the road walker only
		// on request (travel style 2)
		if( parent.walkRange > 0 && parent.walkStyle == 2 && !parent.walkEntity )
			ok = RoadWalk( goal, parent.walkRange );
		else if( parent.walkRange > 0 )
			ok = PathWalk( goal, parent.walkRange );
		else
			ok = TryWalk( goal );
		// the planner gave up near the goal (fences, carts, props): try the game's own steering
		// around obstacles for the last stretch before calling it unreachable
		if( !ok && parent.walkRange > 0 && !parent.steerCancelled && !parent.walkEntity
			&& VecDistance2D( thePlayer.GetWorldPosition(), goal ) < 40.0 )
		{
			ok = AvoidWalk( goal, parent.walkRange );
			if( ok )
				parent.Notify( "Found a way around the obstacle" );
		}
		// still short and the goal is up a ledge (the planner never climbs): climb, plan again,
		// a few times for chains of ledges like the Kaer Morhen tutorial
		climbs = 0;
		while( !ok && climbs < 4 && parent.walkRange > 0 && !parent.steerCancelled && !parent.walkEntity )
		{
			me = thePlayer.GetWorldPosition();
			if( VecDistance2D( me, goal ) > 40.0 || goal.Z < me.Z + 1.0 )
				break;
			climbs += 1;
			climbed = ClimbUp( goal );		// a latent call can't sit inside an if condition
			if( !climbed )
				break;
			ok = PathWalk( goal, parent.walkRange );
		}
		if( parent.walkEntity )
			goal = parent.walkEntity.GetWorldPosition();
		parent.walkEntity = NULL;
		// talk by name: at the trade's map marker the person is loaded now
		if( parent.talkName != "" && ok )
		{
			npc = parent.NpcNamed( parent.talkName, 60.0 );
			if( !npc )
				parent.Notify( "No one called " + parent.talkName + " around " + parent.walkLabel + ": neuro_nearby lists who's here" );
			else
			{
				parent.walkLabel = NPClean( npc.GetDisplayName() );
				goal = npc.GetWorldPosition();
				ok = PathWalk( goal, 2.0 );
				if( ok )
					parent.talkTarget = npc;
			}
		}
		parent.talkName = "";
		if( parent.talkTarget )
			parent.StartTalk( parent.talkTarget );

		dist = VecDistance( thePlayer.GetWorldPosition(), goal );
		parent.NPLog( "walk_end", "mode=latent;ok=" + NPBool( ok ) + ";secs=" + NPF( parent.Now() - t0 ) + ";remaining=" + NPF( dist ) + ";route=" + parent.routeSource + ";reason=" + parent.failReason );
		if( !ok && parent.failReason == "" && parent.steerCancelled )
			parent.failReason = "interrupted";
		else if( !ok && parent.failReason == "" )
			parent.failReason = "blocked";
		if( ok )
			parent.Notify( "Walk to " + parent.walkLabel + " ended: ok=true, " + FloatToStringPrec( dist, 1 ) + " m left (route: " + parent.routeSource + GuideWhyText() + ")." + parent.AroundText() );
		else
			parent.Notify( "Walk to " + parent.walkLabel + " ended: ok=false, reason=" + parent.failReason + ", " + FloatToStringPrec( dist, 1 ) + " m left (route: " + parent.routeSource + GuideWhyText() + ")" );
		if( ok )
		{
			parent.lastWalkFailed = false;
			parent.failRepeat = 0;
		}
		else
			parent.OnWalkFailed( goal );
		if( parent.stashTarget && ok )
			parent.UseStash();
		if( parent.boardTarget && ok )
			parent.ShowBoard( parent.boardTarget );
		if( parent.clueTarget && ok )
			parent.Examine( parent.clueTarget );
		if( parent.useTarget && ok )
			parent.UseNow( parent.useTarget );
		parent.useTarget = NULL;
		parent.boardTarget = NULL;
		parent.clueTarget = NULL;
		// trail: finding a trace often reveals the next one; keep going until none is left
		steps = 0;
		while( parent.trailOn && ok && steps < 30 && !parent.steerCancelled )
		{
			Sleep( 1.0 );		// let the quest enable the next stretch
			nextClue = parent.NextTrailClue( 40.0 );
			if( !nextClue )
				nextClue = parent.NextTrailClue( 80.0 );
			if( !nextClue )
			{
				parent.Notify( "The trail ends here: no more traces within 80 m." + parent.QuestMarkerHint() );
				break;
			}
			goal = nextClue.GetWorldPosition();
			parent.walkLabel = "the next trace";
			parent.Notify( "The trail goes on, " + parent.DirText( goal ) );
			ok = PathWalk( goal, 1.5 );
			if( ok )
				parent.Examine( nextClue );
			else
				parent.Notify( "Can't reach the next trace: try neuro_unstuck() or another way round" );
			steps += 1;
		}
		parent.trailOn = false;
		// signpost pins sit on the post itself, off the walkable ground: being next to one counts
		if( parent.ftPending != '' && ( ok || parent.SignpostHere() ) )
			parent.DoFastTravel( parent.ftPending );
		if( parent.GetCurrentStateName() != 'NeuroProbe_Walk' )
			return;		// UseStash opened a menu or something else took over
		if( parent.fightTarget )
			parent.GotoState( 'NeuroProbe_Fight' );
		else if( parent.lootTarget )
			parent.GotoState( 'NeuroProbe_Loot' );
		else
			parent.GotoState( 'NeuroProbe_Idle' );
	}

	// Follow a route by steering, like a player holding the stick: head for the next corner,
	// switch at 0.8 m, slow down near the end. ActionMoveTo was dropped: it refused to start
	// whenever Geralt was in a combat stance or just off the navmesh, and only steered straight.
	// No progress for 2 s: open a closed door within 3 m once, otherwise report stuck.
	latent function Follow( path : array< Vector >, range : float ) : bool
	{
		var world : CWorld;
		var i, k, aim, side, look : int;
		var pos : Vector;
		var t0, sinceBetter, d, best, reach, limit, firstRecovery, left, right, pauseUntil : float;
		var epos : Vector;
		var ok, done, triedDoor, vaulted : bool;
		var door : CDoorComponent;
		var recoveries, snagWp, snagsHere : int;
		var whiskerMin, carrotReach, smoothYaw, adv, yieldSpent : float;
		var yieldWp, slowTicks, zWp : int;
		var zHigh : float;
		var now, prevPos : Vector;
		var avoidDir, avoidWant, carrot : Vector;
		var snapYaw : bool;

		if( path.Size() == 0 )
			return true;
		world = theGame.GetWorld();
		t0 = parent.Now();
		best = 100000.0;
		side = 1;
		// time allowed: 120 s plus walking time for long routes (~4 m/s with stops)
		limit = 120.0;
		for( k = 1; k < path.Size(); k += 1 )
			limit += VecDistance2D( path[k - 1], path[k] ) / 4.0;
		// on horseback: look further ahead and count a corner reached sooner (no circling at speed)
		look = 3;
		reach = 0.5;
		if( thePlayer.IsUsingHorse() )
		{
			look = 8;
			reach = 2.5;
		}
		FindDoors( 60.0 );
		whiskerMin = 1.4;
		snagWp = -1;
		snapYaw = true;
		yieldWp = -1;
		zWp = -1;
		prevPos = thePlayer.GetWorldPosition();
		parent.steerActive = true;
		while( !done )
		{
			// a person walking about: track them, but only on a path that ends at them (the door and
			// dead-end steps follow paths too, and got turned into straight walks at the person)
			pos = thePlayer.GetWorldPosition();
			if( parent.walkEntity )
			{
				epos = parent.walkEntity.GetWorldPosition();
				if( VecDistance2D( path[ path.Size() - 1 ], epos ) < 4.0 && AbsF( pos.Z - epos.Z ) <= 1.2 && !WallBetween( pos, epos ) )
					path[ path.Size() - 1 ] = epos;
			}
			pos = thePlayer.GetWorldPosition();
			d = VecDistance2D( pos, path[i] );
			// indoors and at doorways: step onto each corner before turning (a 0.5 m+ capture let him
			// cut the inside of turns round door frames, bar counters and table legs)
			// arrival radius from the room round him (A.1): wide turns on open roads, tight in doorways and on
			// stairs, no indoor/outdoor rule: clamp(nearest whisker * 0.4, 0.35, 1.2)
			reach = ClampF( whiskerMin * 0.4, 0.35, 1.2 );
			if( thePlayer.IsUsingHorse() )
				reach = 2.5;
			else if( NearDoor( path[i] ) )
				reach = 0.35;
			if( i == path.Size() - 1 && Reached( pos, path[i], range ) )
			{
				ok = true;
				done = true;
			}
			else if( i < path.Size() - 1 && d <= MaxF( reach, carrotReach ) )
			{
				i += 1;
				best = 100000.0;
				carrotReach = 0;
			}
			else if( !parent.steerActive )
			{
				parent.failReason = "interrupted";
				parent.Notify( "Walk interrupted" );
				done = true;
			}
			else if( parent.Now() - t0 > limit )
			{
				parent.failReason = "timed_out";
				parent.Notify( "Walk timed out" );
				done = true;
			}
			else
			{
				// aim at the furthest of the next few corners Geralt can reach in a straight line
				// with his width; skipping ahead smooths the walk, checking width stops corner-clipping
				aim = i;
				// heading for a doorway point: step onto it first, no skipping past (he went diagonally
				// through the frame from outside once the doorway point became the target)
				for( k = i + 1; k < path.Size() && k <= i + look && !NearDoor( path[i] ); k += 1 )
				{
					if( ( world.NavigationLineTest( pos, path[k], 0.4 ) || ( thePlayer.IsSwimming() && parent.IsDeepWater( path[k] ) ) ) && !NearStuckLine( pos, path[k] ) )
						aim = k;
					if( NearDoor( path[k] ) )
						break;		// a doorway point is aimed at, never skipped: no diagonal through a frame
				}
				if( aim > i )
				{
					i = aim;
					best = 100000.0;
					d = VecDistance2D( pos, path[i] );
					carrotReach = 0;
				}
				parent.steerHeading = VecHeading( path[i] - pos );
				// carrot: round the corner by aiming up to 1.5 m along the next leg, only where a capsule-
				// wide line to that point is clear (else straight at the corner, as before); never at a
				// doorway or for the last point
				carrotReach = 0;
				if( i < path.Size() - 1 && !NearDoor( path[i] ) && !NearDoor( path[i + 1] ) && !thePlayer.IsUsingHorse() && !thePlayer.IsSwimming()
					&& Slope( pos, path[i] ) <= 0.45 && Slope( path[i], path[i + 1] ) <= 0.45 )
				{
					adv = MinF( 1.5, 0.5 * VecDistance2D( path[i], path[i + 1] ) );
					carrot = path[i] + VecNormalize2D( path[i + 1] - path[i] ) * adv;
					if( adv > 0.3 && world.NavigationLineTest( pos, carrot, 0.45 ) && !NearStuckLine( pos, carrot ) && !ActorOnLine( pos, carrot, 0.75 ) )
					{
						parent.steerHeading = VecHeading( carrot - pos );
						carrotReach = adv + 0.3;
					}
				}
				// whiskers (A.1): slide along stalls, railings and walls before touching them; not at a
				// doorway point (the guide's line runs through the middle of the frame already)
				if( !thePlayer.IsUsingHorse() && !thePlayer.IsSwimming() && !NearDoor( path[i] ) )
					parent.steerHeading = Whiskers( parent.steerHeading, whiskerMin );
				// the engine's own navmesh avoidance for knee-high clutter (barrels, benches, cart shafts)
				// the chest-height whiskers pass over; not at doorways or right before a tight corner
				if( parent.navAvoid && !thePlayer.IsUsingHorse() && !thePlayer.IsSwimming() && !NearDoor( path[i] ) && d > 1.8 )
				{
					avoidDir = VecFromHeading( parent.steerHeading );
					avoidWant = avoidDir;
					thePlayer.GetMovingAgentComponent().AdjustRequestedMovementDirectionNavMesh( avoidDir, 2.5, 90.0, 10, 4, avoidWant );
					parent.steerHeading = VecHeading( avoidDir );
				}
				// smoothing: 100 ms time constant on the 0.1 s tick (alpha 0.632), so whisker/avoidance
				// flicker is damped; snaps at doorways, on turns over 110 deg and after a recovery move
				if( snapYaw || NearDoor( path[i] ) || AbsF( AngleDistance( parent.steerHeading, smoothYaw ) ) > 110.0 )
					smoothYaw = parent.steerHeading;
				else
					smoothYaw = AngleNormalize( smoothYaw + 0.632 * AngleDistance( parent.steerHeading, smoothYaw ) );
				snapYaw = false;
				parent.steerHeading = smoothYaw;
				parent.steerSpeed = 1.0;
				if( i == path.Size() - 1 && d < 2.5 )
					parent.steerSpeed = 0.6;
				// someone in the doorway ahead: wait for them (up to 1 s per doorway point) instead of
				// pushing in; after that, on through, the bodies slide past each other
				if( i != yieldWp )
				{
					yieldWp = i;
					yieldSpent = 0;
				}
				if( NearDoor( path[i] ) && d < 3.0 && yieldSpent < 1.0 && ActorNear( path[i], 1.5 ) )
				{
					parent.steerSpeed = 0;
					yieldSpent += 0.1;
				}
				// the route steps up a ledge right ahead (engine routes use NPC climb spots): let
				// the game's climb take it, at walking pace so it climbs rather than vaults
				parent.climbOK = path[i].Z > pos.Z + 0.9 && VecDistance2D( pos, path[i] ) < 3.0 && !thePlayer.IsUsingHorse();
				if( parent.climbOK )
					parent.steerSpeed = 0.6;
				// sprint on long open stretches (free outside combat), run near corners and the goal
				thePlayer.SetSprintToggle( d > 10.0 && !thePlayer.IsInCombat() && !thePlayer.IsSwimming() && !thePlayer.IsInInterior() );
				// ease off within 4 m of a doorway corner: run, not sprint, through door frames
				if( d < 4.0 && NearDoor( path[i] ) && parent.steerSpeed > 0.75 )
					parent.steerSpeed = 0.75;
				// a closed door in front: open it before he reaches it, and hold still while the leaf
				// swings (walking into it slid him off the leaf into the jamb)
				door = DoorAhead( parent.steerHeading );
				if( door )
				{
					door.Open( false, false );
					pauseUntil = parent.Now() + 0.4;
				}
				if( parent.Now() < pauseUntil )
					parent.steerSpeed = 0;
				Sleep( 0.1 );
				if( Watchdog() )
					done = true;
				now = thePlayer.GetWorldPosition();
				// 5. knocked or fallen off (a dock, a balcony): far below the corner he's next to, feet
				// on the ground again -> re-plan from here now, not after the stuck timer
				// (only after a real drop: a ladder top or tall ledge above him is also "far above", and
				// fired this at once before he could climb)
				if( i != zWp )
				{
					zWp = i;
					zHigh = now.Z;
				}
				zHigh = MaxF( zHigh, now.Z );
				if( !done && now.Z < path[i].Z - 2.5 && zHigh - now.Z > 1.5 && VecDistance2D( now, path[i] ) < 3.0 && !thePlayer.IsInAir() && !thePlayer.IsFalling() )
				{
					parent.Notify( "Dropped below the route: finding a new way" );
					parent.failReason = "blocked";
					done = true;
				}
				// 4. pushing on but barely moving for 0.3 s (not while waiting at a door) with something
				// low in front and clear at chest height (a fence, a low wall): vault now
				if( parent.steerSpeed > 0.5 && VecDistance2D( now, prevPos ) < 0.1 )
					slowTicks += 1;
				else
					slowTicks = 0;
				prevPos = now;
				if( !done && slowTicks >= 3 && !vaulted && parent.Now() >= pauseUntil
					&& RayHitDist( parent.steerHeading, 0.45, 1.1 ) < 1.1 && RayHitDist( parent.steerHeading, 1.35, 1.1 ) >= 1.1 )
				{
					vaulted = true;
					slowTicks = 0;
					parent.climbOK = true;
					parent.steerSpeed = 1.0;
					Sleep( 1.0 );
					parent.climbOK = false;
					snapYaw = true;
				}

				// stuck = not getting closer to the corner (sliding along a wall still "moves")
				d = VecDistance2D( thePlayer.GetWorldPosition(), path[i] );
				if( d < best - 0.3 )
				{
					best = d;
					sinceBetter = 0;
				}
				else
					sinceBetter += 0.1;

				if( sinceBetter >= 1.5 && !done )
				{
					Snag( path, i );
					// recover and carry on along the same route; give up only after 3 tries in 5 s
					// (a single snag used to throw the whole guide route away for the planner)
					if( recoveries == 0 || parent.Now() - firstRecovery > 5.0 )
					{
						recoveries = 0;
						firstRecovery = parent.Now();
					}
					recoveries += 1;
					// snags on the same corner however spaced (every ~4 s slipped past the 5 s window and
					// he tried one doorway for a minute)
					if( i == snagWp )
						snagsHere += 1;
					else
					{
						snagWp = i;
						snagsHere = 1;
					}
					if( snagsHere >= 5 )
						recoveries = 4;
					door = parent.FindDoorToward( path[i] );
					if( !door && parent.foundLocked && VecDistance2D( parent.lockedDoorPos, thePlayer.GetWorldPosition() ) <= 3.0 )
						recoveries = 4;		// a locked door in the way: no use retrying it
					if( door && !triedDoor && VecDistance2D( door.GetWorldPosition(), thePlayer.GetWorldPosition() ) <= 3.0 )
					{
						// 1. a closed door the cone missed (approached at a slant)
						triedDoor = true;
						door.Open( false, false );
						parent.Notify( "Opening a door on the way" );
						parent.steerSpeed = 0;
						Sleep( 1.0 );
					}
					else if( recoveries > 3 )
					{
						// the spot just ahead is impassable whatever the navmesh says: the re-plan goes
						// another way instead of the same one
						parent.RememberStuckSpot( thePlayer.GetWorldPosition() + VecNormalize2D( path[i] - thePlayer.GetWorldPosition() ) * 0.8 );
						parent.Notify( "Blocked here: looking for another way" );
						parent.failReason = "blocked";
						if( parent.foundLocked )
						{
							parent.failReason = "locked_door";
							parent.RememberStuckSpot( parent.lockedDoorPos );
							parent.Notify( "A locked door is in the way" );
						}
						done = true;
					}
					else if( !vaulted && RayHitDist( VecHeading( path[i] - thePlayer.GetWorldPosition() ), 0.45, 1.1 ) < 1.1
						&& RayHitDist( VecHeading( path[i] - thePlayer.GetWorldPosition() ), 1.35, 1.1 ) >= 1.1 )
					{
						// 2. something low in front, clear at chest height (a step, root, crate): let the
						// game's climb/vault take it, pushing on
						vaulted = true;
						parent.climbOK = true;
						parent.steerHeading = VecHeading( path[i] - thePlayer.GetWorldPosition() );
						parent.steerSpeed = 1.0;
						Sleep( 1.0 );
						parent.climbOK = false;
					}
					else
					{
						// 3. sidestep to the side with more room (chest-height rays at +-65 deg), then on
						left = RayHitDist( VecHeading( path[i] - thePlayer.GetWorldPosition() ) + 65.0, 1.35, 1.5 );
						right = RayHitDist( VecHeading( path[i] - thePlayer.GetWorldPosition() ) - 65.0, 1.35, 1.5 );
						// at a doorway the rays see an open gap either way: alternate sides to find the frame's centre
						if( NearDoor( path[i] ) )
							side = -side;
						else
						{
							side = 1;
							if( right > left )
								side = -1;
						}
						parent.steerHeading = VecHeading( path[i] - thePlayer.GetWorldPosition() ) + 65.0 * side;
						parent.steerSpeed = 1.0;
						if( NearDoor( path[i] ) )
							Sleep( 0.4 );		// short at a doorway: a full step overshoots into the other jamb
						else
							Sleep( 0.7 );
					}
					best = 100000.0;
					sinceBetter = 0;
					snapYaw = true;
				}
			}
		}
		parent.steerActive = false;
		parent.steerSpeed = 0;
		parent.climbOK = false;
		thePlayer.SetSprintToggle( false );
		return ok;
	}

	// Five chest-height rays (-60, -30, 0, +30, +60 deg, 1.4 m) round the heading: the heading bends away
	// from the sides that are close (up to 45 deg), and minDist gets the nearest hit (1.4 = all clear).
	// Symmetric hits (both jambs of a door) cancel out, so doorways are walked straight through.
	function Whiskers( heading : float, out minDist : float ) : float
	{
		var a, dd, push : float;
		var k : int;

		minDist = 1.4;
		for( k = -2; k <= 2; k += 1 )
		{
			a = 30.0 * (float)k;
			dd = RayHitDist( heading + a, 1.35, 1.4 );
			if( dd < minDist )
				minDist = dd;
			if( k != 0 && dd < 1.4 )
			{
				// a hit on the left (+a) pushes right (-), nearer = harder; the +-30 rays count more
				if( k == -1 || k == 1 )
					push -= SgnF( a ) * ( 1.4 - dd ) / 1.4;
				else
					push -= SgnF( a ) * 0.6 * ( 1.4 - dd ) / 1.4;
			}
		}
		return heading + ClampF( push * 35.0, -45.0, 45.0 );
	}

	// Under a roof (A.2): a ray straight up from 0.5 to 4.5 m above the spot hits something. Works for
	// every house, not only the ones the game marks as interiors.
	function UnderRoof( p : Vector ) : bool
	{
		var a, b, hit, normal : Vector;

		a = p;
		a.Z += 0.5;
		b = p;
		b.Z += 4.5;
		return theGame.GetWorld().StaticTrace( a, b, hit, normal );
	}

	// A closed, unlocked door within 2.2 m in a 60 deg cone ahead.
	function DoorAhead( heading : float ) : CDoorComponent
	{
		var ents : array< CGameplayEntity >;
		var d : CDoorComponent;
		var k : int;
		var me, p : Vector;

		me = thePlayer.GetWorldPosition();
		FindGameplayEntitiesInRange( ents, thePlayer, 2.2, 8 );
		for( k = 0; k < ents.Size(); k += 1 )
		{
			d = (CDoorComponent)ents[k].GetComponentByClassName( 'CDoorComponent' );
			if( !d || d.IsOpen() || d.IsLocked() )
				continue;
			p = ents[k].GetWorldPosition();
			if( AbsF( AngleDistance( VecHeading( p - me ), heading ) ) <= 30.0 )
				return d;
		}
		return NULL;
	}

	// How far a ray from Geralt at this height goes in this direction before hitting something (len if
	// nothing): chest height passes over tables, shin height catches steps and crates.
	function RayHitDist( heading : float, height : float, len : float ) : float
	{
		var a, b, hit, normal : Vector;

		a = thePlayer.GetWorldPosition();
		a.Z += height;
		b = a + VecFromHeading( heading ) * len;
		if( theGame.GetWorld().StaticTrace( a, b, hit, normal ) )
			return VecDistance( a, hit );
		return len;
	}

	// Rise or drop per metre between two points (stairs: well over 0.45).
	function Slope( a : Vector, b : Vector ) : float
	{
		return AbsF( b.Z - a.Z ) / MaxF( VecDistance2D( a, b ), 0.1 );
	}

	// People and animals (not Geralt, not the hidden guide) within range of Geralt.
	function ActorsAround( range : float ) : array< CActor >
	{
		var all, res : array< CActor >;
		var k : int;

		all = GetActorsInRange( thePlayer, range, 30, '', true );
		for( k = 0; k < all.Size(); k += 1 )
			if( all[k] != thePlayer && all[k].GetVisibility() )
				res.PushBack( all[k] );
		return res;
	}

	// Someone standing within dist of the line a -> b (2D, same floor give or take 1.5 m).
	function ActorOnLine( a : Vector, b : Vector, dist : float ) : bool
	{
		var near : array< CActor >;
		var k : int;
		var p, ab : Vector;
		var t, len2 : float;

		near = ActorsAround( 4.0 );
		ab = b - a;
		len2 = ab.X * ab.X + ab.Y * ab.Y;
		if( len2 < 0.01 )
			return false;
		for( k = 0; k < near.Size(); k += 1 )
		{
			p = near[k].GetWorldPosition();
			if( AbsF( p.Z - a.Z ) > 1.5 )
				continue;
			t = ( ( p.X - a.X ) * ab.X + ( p.Y - a.Y ) * ab.Y ) / len2;
			if( t < 0 || t > 1 )
				continue;
			if( VecDistance2D( p, a + ab * t ) < dist )
				return true;
		}
		return false;
	}

	// Someone within dist of a spot (2D, same floor give or take 1.5 m).
	function ActorNear( spot : Vector, dist : float ) : bool
	{
		var near : array< CActor >;
		var k : int;
		var p : Vector;

		near = ActorsAround( 4.5 );
		for( k = 0; k < near.Size(); k += 1 )
		{
			p = near[k].GetWorldPosition();
			if( AbsF( p.Z - spot.Z ) <= 1.5 && VecDistance2D( p, spot ) < dist )
				return true;
		}
		return false;
	}

	// One line per snag, for finding out what Geralt catches on (script log).
	function Snag( path : array< Vector >, i : int )
	{
		var me, door : Vector;
		var h, dd, ad : float;
		var k : int;
		var text : string;
		var near : array< CActor >;
		var who : CActor;

		me = thePlayer.GetWorldPosition();
		h = VecHeading( path[i] - me );
		dd = 1000.0;
		for( k = 0; k < doorPos.Size(); k += 1 )
		{
			if( VecDistance2D( doorPos[k], me ) < dd )
			{
				dd = VecDistance2D( doorPos[k], me );
				door = doorPos[k];
			}
		}
		text = "SNAG at " + FloatToStringPrec( me.X, 1 ) + " " + FloatToStringPrec( me.Y, 1 ) + " " + FloatToStringPrec( me.Z, 1 )
			+ " wp " + IntToString( i ) + "/" + IntToString( path.Size() ) + " [" + FloatToStringPrec( path[i].X, 1 ) + " " + FloatToStringPrec( path[i].Y, 1 ) + "] "
			+ FloatToStringPrec( VecDistance2D( me, path[i] ), 1 ) + " m";
		if( i + 1 < path.Size() )
			text += ", next [" + FloatToStringPrec( path[i + 1].X, 1 ) + " " + FloatToStringPrec( path[i + 1].Y, 1 ) + "]";
		text += ", door " + FloatToStringPrec( dd, 1 ) + " m, rays -45/0/+45: " + FloatToStringPrec( RayHitDist( h - 45.0, 1.35, 1.5 ), 1 )
			+ "/" + FloatToStringPrec( RayHitDist( h, 1.35, 1.5 ), 1 ) + "/" + FloatToStringPrec( RayHitDist( h + 45.0, 1.35, 1.5 ), 1 )
			+ " shin " + FloatToStringPrec( RayHitDist( h, 0.45, 1.1 ), 1 ) + ", interior " + NPBool( thePlayer.IsInInterior() ) + ", route " + parent.routeSource;
		// the nearest person or animal (do NPCs cause snags at all?)
		near = ActorsAround( 2.5 );
		ad = 1000.0;
		for( k = 0; k < near.Size(); k += 1 )
		{
			if( VecDistance2D( near[k].GetWorldPosition(), me ) < ad )
			{
				ad = VecDistance2D( near[k].GetWorldPosition(), me );
				who = near[k];
			}
		}
		if( who )
			text += ", actor " + NPClean( who.GetDisplayName() ) + " " + FloatToStringPrec( ad, 1 ) + " m moving " + NPBool( who.IsMoving() );
		else
			text += ", no actor within 2.5 m";
		parent.NPLog( "snag", text );
	}

	// At the goal: within range AND no wall in between. A plain distance check counted the back wall
	// of the tavern as "at Vesemir" (8 m away, but inside).
	function Reached( pos : Vector, goal : Vector, range : float ) : bool
	{
		// a person: within 3.2 m with no wall counts (benches and tables round them stop the last steps)
		if( parent.walkEntity && range < 3.2 )
			range = 3.2;
		if( VecDistance2D( pos, goal ) > range || AbsF( pos.Z - goal.Z ) > 3.0 )
			return false;
		return VecDistance2D( pos, goal ) <= 2.0 || !WallBetween( pos, goal );
	}

	// A wall (house, fence, rock) between two spots: a physics ray at chest height, which passes over
	// tables and benches. The navmesh line test failed all round Vesemir at his table (furniture), the
	// ray tells inside the tavern (clear) from outside its wall (hit).
	function WallBetween( a : Vector, b : Vector ) : bool
	{
		var hit, normal : Vector;

		a.Z += 1.5;
		b.Z += 1.5;
		return theGame.GetWorld().StaticTrace( a, b, hit, normal );
	}

	// walk_ahead and other short direct walks: a one-corner route.
	latent function TryWalk( goal : Vector ) : bool
	{
		var path : array< Vector >;
		var ok : bool;

		path.PushBack( goal );
		ok = Follow( path, 1.0 );
		return ok;
	}

	// Long trips: plan toward the real goal; when it lies beyond the planned area (or is cut
	// off), the planner returns the route to the reachable spot nearest the goal. Walk that,
	// plan again from there. (Blind 45 m hop points landed in a river.) Stops when a leg gains
	// less than 5 m.
	latent function PathWalk( goal : Vector, range : float ) : bool
	{
		var world : CWorld;
		var me : Vector;
		var z, before : float;
		var hops : int;
		var ok : bool;

		world = theGame.GetWorld();
		parent.planPartialOK = true;
		ok = true;
		while( ok && !parent.steerCancelled && hops < 25 && !Reached( thePlayer.GetWorldPosition(), goal, range + 1.0 ) )
		{
			if( parent.walkEntity )
				goal = parent.walkEntity.GetWorldPosition();
			me = thePlayer.GetWorldPosition();
			// map pins may carry a rough height: put the goal on the ground
			if( !world.NavigationComputeZ( goal, goal.Z - 3.0, goal.Z + 3.0, z ) )
				if( !world.NavigationComputeZ( goal, me.Z - 25.0, me.Z + 25.0, z ) )
					z = goal.Z;
			goal.Z = z;
			before = VecDistance2D( me, goal );
			ok = WalkRoute( goal, range );
			if( parent.lastPlanPartial )
			{
				ok = before - VecDistance2D( thePlayer.GetWorldPosition(), goal ) >= 5.0;
				if( !ok )
					parent.Notify( "Not getting closer to " + parent.walkLabel );
			}
			hops += 1;
		}
		parent.planPartialOK = false;
		if( parent.walkEntity )
			goal = parent.walkEntity.GetWorldPosition();
		return Reached( thePlayer.GetWorldPosition(), goal, range + 1.5 );
	}

	// One planned route: try the planner modes in order and follow it. When stuck, re-plan once
	// from where Geralt stands (the new route avoids what blocked him only if the navmesh knows
	// about it, but a fresh start point often gets round a corner he snagged on).
	// Long trips: follow roads toward the goal (the horse's own road query), steer around obstacles
	// off-road (the horse's avoidance), stay out of deep water unless exploring. Every 4 s without
	// real progress, plan and walk one leg with the grid planner. The last 35 m: the normal route (guide,
	// then planner) via PathWalk. Only on travel style "road": on the 175 m test it took 71 s against
	// ~60 s for guide hops.
	latent function RoadWalk( goal : Vector, range : float ) : bool
	{
		var mac : CMovingAgentComponent;
		var me, desired, dir : Vector;
		var onRoad, roadTold, ok : bool;
		var spent, sinceCheck, lastD, d, roadOff : float;

		mac = thePlayer.GetMovingAgentComponent();
		lastD = VecDistance2D( thePlayer.GetWorldPosition(), goal );
		while( !parent.steerCancelled && spent < 900.0 )
		{
			me = thePlayer.GetWorldPosition();
			d = VecDistance2D( me, goal );
			if( d < 35.0 )
				break;
			desired = VecNormalize2D( goal - me );
			dir = desired;
			onRoad = false;
			if( roadOff <= 0 )
				onRoad = mac.StartRoadFollowing( 5.0, 60.0, 25.0, dir );
			// a road that turns away from the goal is no help
			if( onRoad && AbsF( AngleDistance( VecHeading( dir ), VecHeading( desired ) ) ) > 100.0 )
			{
				onRoad = false;
				roadOff = 8.0;
				mac.ResetRoadFollowing();
				dir = desired;
			}
			if( onRoad && !roadTold )
			{
				roadTold = true;
				parent.Notify( "Following the road toward " + parent.walkLabel );
			}
			if( !onRoad )
				mac.AdjustRequestedMovementDirectionNavMesh( dir, 5.0, 90.0, 10, 6, desired );
			// deep water ahead and not exploring: let the planner find the dry way (it prices water)
			if( parent.walkStyle != 3 && !thePlayer.IsSwimming() && parent.IsDeepWater( me + dir * 4.0 ) )
			{
				Leg( goal, range );
				roadOff = 6.0;
				lastD = VecDistance2D( thePlayer.GetWorldPosition(), goal );
				sinceCheck = 0;
				spent += 5.0;	// a planner that fails at once must not loop here forever
			}
			else
			{
			parent.steerHeading = VecHeading( dir );
			parent.steerSpeed = 1.0;
			parent.steerActive = true;
			thePlayer.SetSprintToggle( !thePlayer.IsInCombat() && !thePlayer.IsSwimming() );
			Sleep( 0.2 );
			spent += 0.2;
			sinceCheck += 0.2;
			roadOff -= 0.2;
			if( !parent.steerActive )
				parent.steerCancelled = true;	// the real stick took over
			if( sinceCheck >= 4.0 )
			{
				sinceCheck = 0;
				d = VecDistance2D( thePlayer.GetWorldPosition(), goal );
				if( lastD - d < 3.0 )
				{
					// stuck or the road winds away: one planned leg, then off-road for a bit
					Leg( goal, range );
					roadOff = 6.0;
				}
				lastD = VecDistance2D( thePlayer.GetWorldPosition(), goal );
			}
			}
		}
		parent.steerActive = false;
		parent.steerSpeed = 0;
		thePlayer.SetSprintToggle( false );
		mac.ResetRoadFollowing();
		if( parent.steerCancelled )
			return false;
		ok = PathWalk( goal, range );	// 'return latentCall()' doesn't compile
		return ok;
	}

	// Short stretch by steering only, with the game's navmesh avoidance bending the direction
	// around whatever is in the way. Gives up after 3 s without getting closer (20 s at most).
	latent function AvoidWalk( goal : Vector, range : float ) : bool
	{
		var mac : CMovingAgentComponent;
		var me, desired, dir : Vector;
		var spent, since, d, best : float;

		mac = thePlayer.GetMovingAgentComponent();
		best = 100000.0;
		while( spent < 20.0 && !parent.steerCancelled )
		{
			me = thePlayer.GetWorldPosition();
			d = VecDistance2D( me, goal );
			if( Reached( me, goal, range ) )
				break;
			desired = VecNormalize2D( goal - me );
			dir = desired;
			mac.AdjustRequestedMovementDirectionNavMesh( dir, 5.0, 120.0, 12, 6, desired );
			parent.steerHeading = VecHeading( dir );
			parent.steerSpeed = 1.0;
			if( d < 3.0 )
				parent.steerSpeed = 0.6;
			parent.steerActive = true;
			Sleep( 0.2 );
			spent += 0.2;
			if( !parent.steerActive )
				parent.steerCancelled = true;
			if( Watchdog() )
				break;
			if( d < best - 0.3 )
			{
				best = d;
				since = 0;
			}
			else
			{
				since += 0.2;
				if( since > 3.0 )
					break;
			}
		}
		parent.steerActive = false;
		parent.steerSpeed = 0;
		return Reached( thePlayer.GetWorldPosition(), goal, range + 1.5 );
	}

	// Walk straight at the goal for a few seconds with climbing allowed: the game's own climb
	// (explorationStateClimb) picks up a ledge in front, the same as pushing the stick into it.
	// True if Geralt got higher.
	latent function ClimbUp( goal : Vector ) : bool
	{
		var me : Vector;
		var z0, spent : float;

		me = thePlayer.GetWorldPosition();
		z0 = me.Z;
		parent.climbOK = true;
		while( spent < 4.0 && !parent.steerCancelled )
		{
			me = thePlayer.GetWorldPosition();
			parent.steerHeading = VecHeading( goal - me );
			parent.steerSpeed = 0.6;		// walking: the climb aims for the top of the ledge, not a vault
			parent.steerActive = true;
			Sleep( 0.2 );
			spent += 0.2;
			if( !parent.steerActive )
				parent.steerCancelled = true;
		}
		parent.climbOK = false;
		parent.steerActive = false;
		parent.steerSpeed = 0;
		me = thePlayer.GetWorldPosition();
		if( me.Z < z0 + 0.8 )
			return false;
		parent.Notify( "Climbed up a ledge (" + FloatToStringPrec( me.Z - z0, 1 ) + " m)" );
		return true;
	}

	// One planned leg toward the goal (partial routes allowed), used to get unstuck on long trips.
	latent function Leg( goal : Vector, range : float ) : bool
	{
		var ok : bool;

		parent.steerActive = false;
		parent.planPartialOK = true;
		ok = WalkRoute( goal, range );
		parent.planPartialOK = false;
		return ok;
	}

	// The engine's own navmesh route through TW3SE (tested 2026-11-29): a hidden Nilfgaardian squire
	// (a template with an AI of its own) spawned at the goal follows Geralt, the one AI move the game
	// runs for a script-spawned NPC (point moves and other follow targets are ignored), and its
	// footsteps reversed are the way there, round fences and through doors. It walks ~2 m/s, so goals
	// past 90 m go in 80 m hops (partial). False when it stalls (no way through) or TW3SE fails.
	latent function GuideRoute( goal : Vector, out path : array< Vector > ) : bool
	{
		var me, aim, p : Vector;
		var trail, raw, cands : array< Vector >;
		var r, ringWait : float;
		var ci, k : int;
		var exact0, nearDoor : bool;
		var near : array< CGameplayEntity >;
		var reply, a, b, c, rest, speed : string;
		var spent, still, limit, d, best, lost, apart : float;
		var i, join : int;
		var tried : bool;
		var mac : CMovingAgentComponent;
		var world : CWorld;
		var dir, desired : Vector;

		path.Clear();
		guideWhy = "";
		me = thePlayer.GetWorldPosition();
		aim = goal;
		// already failed for this goal in this walk (fallback hops and climb retries land here again)
		for( i = 0; i < guideFails.Size(); i += 1 )
			if( VecDistance2D( guideFails[i], goal ) < 3.0 )
				return false;
		parent.lastPlanPartial = VecDistance2D( me, goal ) > 120.0;
		if( parent.lastPlanPartial )
			aim = me + VecNormalize2D( goal - me ) * 110.0;
		aim = parent.SnapToWalkable( aim );		// TW3SE's safe_spot found nothing at some quest pins
		// Where the guide starts: not on the goal itself (goals are often people: a quest pin sits on
		// Vesemir, and a guide inside someone's capsule never moves), and not in the pocket of navmesh
		// that the furniture round a table leaves. Candidates on rings 1.5, 2.5 and 3.5 m out, toward
		// Geralt first, each with no wall to the goal (never on Geralt's side of a house wall) and at the
		// goal's height (not snapped onto a stall counter, a cart or a roof).
		cands.Clear();
		// open ground (nobody standing on the goal): the exact spot first, given 0.8 s
		FindGameplayEntitiesCloseToPoint( near, aim, 1.0, 3, '', 0, NULL, 'CActor' );
		exact0 = near.Size() == 0;
		if( exact0 )
			cands.PushBack( aim );
		if( !parent.lastPlanPartial && VecDistance2D( me, aim ) > 2.0 )
		{
			for( r = 1.5; r < 4.0; r += 1.0 )
			{
				for( i = 0; i < 8; i += 1 )
				{
					p = aim + VecFromHeading( VecHeading( me - aim ) + 45.0 * (float)i ) * r;
					if( cands.Size() < 5 && theGame.GetWorld().NavigationFindSafeSpot( p, 0.5, 1.0, dir )
						&& AbsF( dir.Z - p.Z ) <= 1.2 && VecDistance2D( dir, aim ) > 0.8
						&& !WallBetween( dir, aim ) && !NearAny( cands, dir, 0.7 ) )
						cands.PushBack( dir );
				}
			}
			// then out of a stall pocket (Bram's cart, crates and fence: the chest-height ray passes over
			// them, the navmesh doesn't): 5.5 and 8 m out toward Geralt. Behind a house wall (Vesemir)
			// these fail the wall check and drop out.
			for( r = 5.5; r < 9.0; r += 2.5 )
			{
				for( i = -1; i <= 1; i += 1 )
				{
					p = aim + VecFromHeading( VecHeading( me - aim ) + 45.0 * (float)i ) * r;
					if( VecDistance2D( me, aim ) > r + 2.0 && theGame.GetWorld().NavigationFindSafeSpot( p, 0.5, 1.5, dir )
						&& AbsF( dir.Z - p.Z ) <= 1.2 && !WallBetween( dir, aim ) && !NearAny( cands, dir, 1.0 ) )
						cands.PushBack( dir );
				}
			}
		}
		if( cands.Size() == 0 )
			cands.PushBack( aim );
		ci = 0;
		aim = cands[0];
		// 3.0x walks the guide 4.1 m/s instead of 1.55 (measured on open ground; 2.2x: 3.6); near
		// doors it clipped door frames and stalled, so 1.0x when it starts near a door (Geralt being
		// indoors doesn't matter: waiting at a door, that kept a guide from 30 m out at walking pace)
		FindDoors( 150.0 );
		for( k = 0; k < doorPos.Size(); k += 1 )
			if( VecDistance2D( doorPos[k], aim ) < 12.0 )
				nearDoor = true;
		speed = "3.0";
		if( nearDoor )
			speed = "1.0";
		// '/' in the template path becomes '\' in Lua: a backslash in a script string is an escape.
		// One guide is kept between walks (parked by GuideGone): a teleported guide sets off at once,
		// a fresh spawn stands ~5 s before its AI starts. It goes exactly to aim (already on the navmesh):
		// TW3SE's safe_spot moved goals out of the tavern.
		reply = TW3SE_Lua( "local s = {X = " + FloatToStringPrec( aim.X, 2 ) + ", Y = " + FloatToStringPrec( aim.Y, 2 ) + ", Z = " + FloatToStringPrec( aim.Z, 2 ) + ", W = 1}; local how = 'kept'; "
			+ "if NG and w3.valid(NG) then NG:Teleport(s) else how = 'fresh'; "
			+ "NG = w3.spawn(('characters/npc_entities/crowd_npc/nilfgaard_soldier/nilfgaard_squire_lvl2.w2ent'):gsub('/', string.char(92)), s); if not NG then return 'nospawn' end; "
			+ "w3.ai.set_attitude(NG, 'friendly'); w3.ai.immortal(NG, true); w3.ai.set_group(NG, 'animals_peacefull'); NG:SetVisibility(false); "
			+ "end; "
			+ "if NGID then pcall(function() w3.ai.cancel(NG, NGID) end) end; NGID = w3.ai.follow(NG, {run = true, teleport = false, distance = 1.5}); return 'ok ' .. how" );
		if( StrBeginsWith( reply, "ok" ) == false )
		{
			guideWhy = "no spawn";
			parent.NPLog( "guide", "start=" + reply );
			GuideGone();
			return false;
		}
		// a kept guide sets off at once, so a spot it doesn't leave within 1.5 s is a dead pocket;
		// a fresh one needs its ~5 s AI start first
		ringWait = 1.5;
		if( reply == "ok fresh" )
			ringWait = 4.0;
		parent.Notify( "Asking the game for the way to " + parent.walkLabel );
		limit = 20.0 + VecDistance2D( me, aim ) * 1.5;
		mac = thePlayer.GetMovingAgentComponent();
		world = theGame.GetWorld();
		join = -1;
		best = 100000.0;
		while( join < 0 && guideWhy == "" && !parent.steerCancelled )
		{
			Sleep( 0.25 );
			spent += 0.25;
			if( !parent.steerActive && tried )
				parent.steerCancelled = true;	// the real stick took over
			reply = TW3SE_Lua( "if not NG then return '' end; local p = NG:GetWorldPosition(); return string.format('%.2f %.2f %.2f', p.X, p.Y, p.Z)" );
			if( !StrSplitFirst( reply, " ", a, rest ) || !StrSplitFirst( rest, " ", b, c ) )
			{
				guideWhy = "lost";
				break;
			}
			p = Vector( StringToFloat( a ), StringToFloat( b ), StringToFloat( c ), 1.0 );
			// hasn't set off from this spot (a pocket among furniture): try the next spot
			if( trail.Size() <= 1 && ci + 1 < cands.Size() && ( still >= ringWait || ( ci == 0 && exact0 && ringWait < 2.0 && still >= 0.8 ) ) )
			{
				ci += 1;
				aim = cands[ci];
				trail.Clear();
				still = 0;
				TW3SE_Lua( "if NG and w3.valid(NG) then NG:Teleport({X = " + FloatToStringPrec( aim.X, 2 ) + ", Y = " + FloatToStringPrec( aim.Y, 2 ) + ", Z = " + FloatToStringPrec( aim.Z, 2 ) + ", W = 1}) end; return ''" );
				continue;
			}
			// a teleport can show up seconds late: the old spot must not start the trail
			if( trail.Size() == 0 && VecDistance2D( p, aim ) > 6.0 )
			{
				still += 0.25;
				if( still >= 10.0 )
					guideWhy = "no start";
				// meanwhile set off toward where it will start, over open ground
				me = thePlayer.GetWorldPosition();
				parent.steerSpeed = 0;
				if( VecDistance2D( me, aim ) > 4.0 && world.NavigationLineTest( me, aim, 0.4 ) )
				{
					parent.steerHeading = VecHeading( aim - me );
					parent.steerSpeed = 1.0;
				}
				parent.steerActive = true;
				tried = true;
				continue;
			}
			if( trail.Size() == 0 || VecDistance( p, trail[ trail.Size() - 1 ] ) >= 1.0 )
			{
				trail.PushBack( p );
				still = 0;
				WatchdogFeed();		// the guide is coming: Geralt waiting for it isn't "stuck"
				// speed it up only once it walks: a multiplier set before a fresh guide's AI starts
				// froze it for good (2026-11-30: every guide of a new session stood still)
				if( trail.Size() == 2 && speed != "1.0" )
					TW3SE_Lua( "if NG and w3.valid(NG) then pcall(function() NG:SetAnimationSpeedMultiplier(" + speed + ") end) end; return ''" );
			}
			else
				still += 0.25;
			// meet halfway: Geralt joins the trail wherever he reaches it (the guide's end at the latest)
			me = thePlayer.GetWorldPosition();
			for( i = 0; i < trail.Size() && join < 0; i += 1 )
				if( VecDistance2D( me, trail[i] ) <= 2.5 && AbsF( me.Z - trail[i].Z ) < 2.0 && world.NavigationLineTest( me, trail[i], 0.4 ) )
					join = i;		// the line test: a trail point 2 m away can be behind a wall
			if( join < 0 && VecDistance2D( me, p ) <= 3.0 && world.NavigationLineTest( me, p, 0.4 ) )
				join = trail.Size() - 1;
			if( join >= 0 )
				break;
			apart = VecDistance2D( me, p );
			// why it gives up: never left any spot / came close but a wall is between them (no way
			// round: the follow tree just gets as near as it can) / stopped on the way / out of time
			if( trail.Size() <= 1 && still >= MaxF( ringWait * 2.0, 4.0 ) && ci + 1 >= cands.Size() )
				guideWhy = "no start";
			else if( trail.Size() > 1 && still >= 3.0 && WallBetween( me, p ) )
				guideWhy = "no meet";
			else if( trail.Size() > 1 && still >= 6.0 )
				guideWhy = "stalled";
			else if( spent >= limit )
				guideWhy = "timeout";
			// meanwhile head toward the guide, bent round obstacles; stand once that stops gaining
			d = apart;
			if( d < best - 0.3 )
			{
				best = d;
				lost = 0;
			}
			else
				lost += 0.25;
			dir = VecNormalize2D( p - me );
			desired = dir;
			mac.AdjustRequestedMovementDirectionNavMesh( dir, 5.0, 120.0, 12, 6, desired );
			parent.steerHeading = VecHeading( dir );
			// only over open ground: with a wall between them (guide inside a house) he walked into the
			// wall; now he stands (stick zeroed) and the guide comes round to him
			parent.steerSpeed = 1.0;
			if( lost > 2.0 || thePlayer.IsSwimming() || !world.NavigationLineTest( me, p, 0.4 ) )
				parent.steerSpeed = 0;
			parent.steerActive = true;
			thePlayer.SetSprintToggle( parent.steerSpeed > 0 && d > 10.0 && !thePlayer.IsInCombat() && !thePlayer.IsInInterior() );
			tried = true;
		}
		parent.steerSpeed = 0;
		thePlayer.SetSprintToggle( false );
		GuideGone();
		WatchdogFeed();		// the guide loop has its own give-up rules; the next stage starts fresh
		parent.NPLog( "guide", "join=" + IntToString( join ) + ";why=" + guideWhy + ";secs=" + NPF( spent ) + ";points=" + IntToString( trail.Size() ) + ";spot=" + IntToString( ci + 1 ) + "/" + IntToString( cands.Size() ) );
		if( join < 0 )
		{
			if( guideWhy == "" )
				guideWhy = "stopped";
			guideFails.PushBack( goal );
			parent.steerActive = false;
			return false;
		}
		// the trail reversed (from where Geralt joined back to the guide's start), then the goal; a hop
		// ends where the guide started (a free spot), the real goal was already made walkable
		for( i = join; i >= 0; i -= 1 )
			raw.PushBack( trail[i] );
		if( !parent.lastPlanPartial )
			raw.PushBack( goal );
		PruneToCorners( raw, path );
		parent.NPLog( "guide", "route=" + IntToString( raw.Size() ) + "->" + IntToString( path.Size() ) + " points" );
		return true;
	}

	// ---- whole-walk progress watchdog: Geralt hasn't moved 1.5 m in 8 s and no guide is coming
	// (fed by GuideRoute while its guide moves) -> the walk ends, reason "blocked". Catches walking on
	// the spot against a wall and waiting forever, whatever stage of the walk he's in.
	private var wdPos : Vector;
	private var wdT : float;
	private var wdTripped : bool;

	function WatchdogReset()
	{
		wdPos = thePlayer.GetWorldPosition();
		wdT = parent.Now();
		wdTripped = false;
	}

	function WatchdogFeed()
	{
		wdPos = thePlayer.GetWorldPosition();
		wdT = parent.Now();
	}

	function Watchdog() : bool
	{
		if( wdTripped )
			return true;
		if( VecDistance( thePlayer.GetWorldPosition(), wdPos ) >= 1.5 )
		{
			WatchdogFeed();
			return false;
		}
		if( parent.Now() - wdT < 8.0 )
			return false;
		wdTripped = true;
		parent.failReason = "blocked";
		parent.steerCancelled = true;		// every stage of the walk stops on this
		parent.Notify( "Geralt hasn't got anywhere for 8 s: giving up on " + parent.walkLabel );
		return true;
	}

	// Out of the building by the nearest door: a guide to a point 1 m inside it (inside one house the
	// guide works; plain steering got lost among the tables), then 2.5 m on through it (the threshold
	// still counts as inside). True when he got out.
	latent function LeaveBuilding( stepOut : bool ) : bool
	{
		var door, inside, doorIn, outside, beyond, p : Vector;
		var path : array< Vector >;
		var ok : bool;
		var k : int;
		var far : float;

		inside = thePlayer.GetWorldPosition();
		if( !NearestDoor( door ) )
			return false;
		parent.Notify( "Heading out the door first" );
		doorIn = door + VecNormalize2D( inside - door ) * 1.0;
		if( theGame.GetWorld().NavigationFindSafeSpot( doorIn, 0.5, 1.0, beyond ) )
			doorIn = beyond;
		ok = GuideRoute( doorIn, path );
		if( ok )
			ok = Follow( path, 1.0 );
		else
			ok = PlannerWalk( doorIn, 1.0 );	// he's in a pocket the guide won't enter (behind the bar)
		// at the door: the outdoor guide can start now; its meet-halfway step walks him out through the
		// open doorway (stepping out first is the fallback when that doesn't work)
		if( !stepOut )
			return ok;
		// the way out: of the spots 3 m round the door with a clear line from it, the one farthest from
		// where he started, i.e. straight out (the line Geralt->door crossed the wall at a slant into the
		// frame; a "wall between" test failed too: the ray from inside passes the open doorway)
		outside = door + VecNormalize2D( door - doorIn ) * 2.5;
		far = 0;
		for( k = 0; k < 8; k += 1 )
		{
			p = door + VecFromHeading( 45.0 * (float)k ) * 3.0;
			if( theGame.GetWorld().NavigationFindSafeSpot( p, 0.5, 1.0, beyond )
				&& !WallBetween( door, beyond ) && VecDistance2D( inside, beyond ) > far )
			{
				far = VecDistance2D( inside, beyond );
				outside = beyond;
			}
		}
		ok = TryWalk( outside );
		return !thePlayer.IsInInterior();
	}

	// A short walk on the grid planner alone (all its modes), for getting out of pockets a guide won't
	// enter: it leaves them fine, but doesn't come in to Geralt (behind the bar, like a house).
	latent function PlannerWalk( goal : Vector, range : float ) : bool
	{
		var path : array< Vector >;
		var mode : int;
		var planned, ok : bool;

		for( mode = 0; mode <= 3 && !planned; mode += 1 )
			planned = PlanPath( thePlayer.GetWorldPosition(), goal, range, mode, path );
		if( !planned )
			return false;
		ok = Follow( path, range );
		return ok;
	}

	// The unlocked door nearest Geralt (within 30 m), on the navmesh.
	function NearestDoor( out spot : Vector ) : bool
	{
		var k : int;
		var best : float;
		var me, s : Vector;

		FindDoors( 30.0 );
		me = thePlayer.GetWorldPosition();
		best = 100000.0;
		for( k = 0; k < doorPos.Size(); k += 1 )
		{
			if( VecDistance2D( doorPos[k], me ) < best )
			{
				best = VecDistance2D( doorPos[k], me );
				spot = doorPos[k];
			}
		}
		if( best > 30.0 )
			return false;
		if( theGame.GetWorld().NavigationFindSafeSpot( spot, 0.5, 2.0, s ) )
			spot = s;
		return true;
	}

	// A walkable spot 4-10 m from Geralt with a straight clear line to it: out of a dead end (the grass
	// strip behind the tavern isn't joined to the navmesh the guide uses) before asking the guide again.
	function EscapeSpot( out spot : Vector ) : bool
	{
		var me, p, s : Vector;
		var r : float;
		var k : int;
		var world : CWorld;

		world = theGame.GetWorld();
		me = thePlayer.GetWorldPosition();
		for( r = 4.0; r < 11.0; r += 3.0 )
		{
			for( k = 0; k < 8; k += 1 )
			{
				p = me + VecFromHeading( 45.0 * (float)k ) * r;
				if( world.NavigationFindSafeSpot( p, 0.5, 1.5, s ) && AbsF( s.Z - me.Z ) < 2.0
					&& VecDistance2D( s, me ) > 3.0 && world.NavigationLineTest( me, s, 0.4 ) )
				{
					spot = s;
					return true;
				}
			}
		}
		return false;
	}

	function NearAny( pts : array< Vector >, p : Vector, d : float ) : bool
	{
		var k : int;

		for( k = 0; k < pts.Size(); k += 1 )
			if( VecDistance2D( pts[k], p ) < d )
				return true;
		return false;
	}

	// Keep only the corners of a breadcrumb trail (1 m apart): a point stays when the straight line from
	// the last kept point to the one after it isn't clear (0.45 m wide: off door jambs). Steps and door
	// thresholds stay whatever the line test says (checked first: a shallow stair can pass it).
	function PruneToCorners( raw : array< Vector >, out path : array< Vector > )
	{
		var world : CWorld;
		var j : int;
		var last : Vector;

		path.Clear();
		if( raw.Size() == 0 )
			return;
		world = theGame.GetWorld();
		// doorPos: GuideRoute (the only caller) scanned 150 m round the same spot just before
		path.PushBack( raw[0] );
		last = raw[0];
		for( j = 1; j < raw.Size() - 1; j += 1 )
		{
			if( AbsF( raw[j].Z - raw[j - 1].Z ) > 0.3 || AbsF( raw[j + 1].Z - raw[j].Z ) > 0.3 || NearDoor( raw[j] )
				|| !world.NavigationLineTest( last, raw[j + 1], 0.45 ) )
			{
				path.PushBack( raw[j] );
				last = raw[j];
			}
		}
		if( raw.Size() > 1 )
			path.PushBack( raw[ raw.Size() - 1 ] );
	}

	// park the guide (hidden, standing) for the next walk
	function GuideGone()
	{
		var me, away : Vector;

		// out of the way: it stops where it met Geralt (often in the doorway he's about to walk
		// through) and has a body, so it stood there as an invisible wall. 30 m back from the goal.
		me = thePlayer.GetWorldPosition();
		away = parent.SnapToWalkable( me + VecNormalize2D( me - parent.walkTarget ) * 30.0 );
		TW3SE_Lua( "if NG and w3.valid(NG) then pcall(function() NG:SetAnimationSpeedMultiplier(1.0) end); if NGID then pcall(function() w3.ai.cancel(NG, NGID) end) end; "
			+ "NG:Teleport({X = " + FloatToStringPrec( away.X, 2 ) + ", Y = " + FloatToStringPrec( away.Y, 2 ) + ", Z = " + FloatToStringPrec( away.Z, 2 ) + ", W = 1}) end; NGID = nil; return ''" );
	}

	function GuideWhyText() : string
	{
		if( guideWhy != "" && parent.routeSource != "guide" )
			return ", guide: " + guideWhy;
		return "";
	}

	latent function WalkRoute( goal : Vector, range : float ) : bool
	{
		var path : array< Vector >;
		var mode, attempt : int;
		var ok, planned, guided, stepped : bool;
		var spot, me, end : Vector;
		var direct : bool;
		var check : string;

		// short and clear outdoors: just walk it. The guide costs ~5 s to start and the planner steps
		// carefully; Follow still has whiskers and snag recovery, and a failure falls through below
		me = thePlayer.GetWorldPosition();
		end = parent.SnapToWalkable( goal );
		if( VecDistance2D( end, goal ) > 1.0 )
			end = goal;
		direct = !thePlayer.IsSwimming() && VecDistance2D( me, goal ) < 30.0 && AbsF( end.Z - me.Z ) < 3.0
			&& !thePlayer.IsInInterior() && !UnderRoof( me )
			&& theGame.GetWorld().NavigationLineTest( me, end, 0.4 ) && !WallBetween( me, end ) && !NearStuckLine( me, end );
		if( direct )
		{
			// the last check (a Lua call), only once the cheap ones passed; the reason goes to the
			// script log so a too-strict check or a broken query shows up there
			check = NPTW3SEWalkCheck( me, end );
			if( check != "yes" )
			{
				direct = false;
				parent.NPLog( "direct_walk_skipped", NPClean( parent.walkLabel ) + ": " + check );
			}
		}
		if( direct )
		{
			path.PushBack( end );
			parent.routeSource = "direct";
			ok = Follow( path, range );
			if( ok || parent.steerCancelled )
				return ok;
			path.Clear();
		}

		// first choice: the engine's navmesh route, walked by a hidden guide (GuideRoute). Indoors with the goal
		// beyond the walls: a guide follows Geralt out of a house but not into one (it wanders round
		// outside for a minute), so leave by the door first
		if( !thePlayer.IsSwimming() && !escaped && ( thePlayer.IsInInterior() || UnderRoof( thePlayer.GetWorldPosition() ) )
			&& !UnderRoof( goal ) && WallBetween( thePlayer.GetWorldPosition(), goal )
			&& VecDistance2D( thePlayer.GetWorldPosition(), goal ) > 12.0 && !doorTried )
		{
			doorTried = true;
			stepped = LeaveBuilding( false );
		}
		if( !thePlayer.IsSwimming() )
		{
			guided = GuideRoute( goal, path );
			// the guide came close but a wall stayed between them, or never set off: Geralt may stand
			// in a dead end (the grass strip behind the tavern); step out once and ask again
			if( !guided && !escaped && !parent.steerCancelled && !thePlayer.IsInInterior() && !UnderRoof( thePlayer.GetWorldPosition() )
				&& ( guideWhy == "no meet" || guideWhy == "no start" ) )
			{
				escaped = true;
				if( EscapeSpot( spot ) )
				{
					parent.Notify( "Stepping out of a dead end first" );
					stepped = TryWalk( spot );
					guideFails.Clear();
					guided = GuideRoute( goal, path );
				}
			}
			// indoors (the guide's first go wasn't the door step): leave by the door, ask again
			else if( !guided && !escaped && !parent.steerCancelled && ( thePlayer.IsInInterior() || UnderRoof( thePlayer.GetWorldPosition() ) )
				&& ( guideWhy == "no meet" || guideWhy == "no start" || guideWhy == "stalled" ) )
			{
				escaped = true;
				stepped = LeaveBuilding( true );
				if( stepped )
				{
					guideFails.Clear();
					guided = GuideRoute( goal, path );
				}
			}
			if( guided )
				parent.routeSource = "guide";
			// a hop: hand over 15 m before its end, so the next guide is already out while he walks on
			if( guided && parent.lastPlanPartial )
				ok = Follow( path, 15.0 );
			else if( guided )
				ok = Follow( path, range );
			if( ok || parent.steerCancelled )
				return ok;
		}
		parent.lastPlanPartial = false;
		for( attempt = 0; attempt < 4 && !ok && !parent.steerCancelled; attempt += 1 )
		{
			// fallback: the grid planner over navmesh probes (ComputeZ, LineTest, obstacle distance)
			planned = false;
			for( mode = 0; mode <= 3 && !planned; mode += 1 )
				planned = PlanPath( thePlayer.GetWorldPosition(), goal, range, mode, path );
			if( !planned )
			{
				parent.failReason = "no_route";
				parent.Notify( "No route to " + parent.walkLabel );
				return false;
			}
			parent.routeSource = "planner";
			parent.NPLog( "route", parent.walkLabel + ": " + IntToString( path.Size() ) + " legs (mode " + IntToString( mode - 1 ) + ")" );
			if( parent.lastPlanPartial )
				ok = Follow( path, 1.5 );
			else
				ok = Follow( path, range );
		}
		if( !ok && !parent.steerCancelled )
			parent.Notify( "Couldn't get past an obstacle on the way to " + parent.walkLabel );
		return ok;
	}

	// neuro_path_test: plan with every mode and report, no walking.
	latent function PlanReport( goal : Vector, range : float )
	{
		var path : array< Vector >;
		var mode : int;
		var text : string;
		var planned : bool;

		text = "path_test " + parent.walkLabel + ":";
		for( mode = 0; mode <= 3; mode += 1 )
		{
			planned = PlanPath( thePlayer.GetWorldPosition(), goal, range, mode, path );
			text += " m" + IntToString( mode ) + "=" + NPBool( planned );
			if( planned )
				text += "(" + IntToString( path.Size() ) + " legs";
			else
				text += "(";
			text += ", " + IntToString( parent.planExpanded ) + " cells, " + FloatToStringPrec( parent.planSecs, 2 ) + " s)";
			if( mode == 0 && !planned )
				text += " [" + parent.planLog + "]";
		}
		parent.Notify( text );
	}

	// Grid A* over the navmesh. A node is walkable where NavigationComputeZ finds floor near its
	// parent's height, and an edge exists where NavigationLineTest says the straight segment is
	// clear (true = clear, as vanilla's dodge and charge checks use it). The result is trimmed to
	// the corners, ready for the straight-line move.
	// Speed: the cell arrays live in the state and a cell is only reset the first time a plan touches
	// it (planGen stamps: no 20 000-cell refill per plan), the open list is a binary heap, and the
	// search leans toward the goal (heuristic x1.3: slightly longer routes, far fewer cells).
	// Reach: 1 m cells (2 m missed doorways) cover 140 m; far outdoor goals use 2 m cells, 280 m.
	// Longer trips go in hops that re-plan as new ground loads.
	latent function PlanPath( start : Vector, goal : Vector, range : float, mode : int, out path : array< Vector > ) : bool
	{
		var world : CWorld;
		var rawSwim : array< bool >;
		var nodes : array< int >;
		var raw : array< Vector >;
		var wl, cell, half, cap, minX, minY, z, ng, t0 : float;
		var w, n, i, j, k, cur, cx, cy, nx, ny, ni, startIdx, goalIdx, expanded, ox, oy : int;
		var cpos, npos, nearest, center : Vector;
		var noFloor, lineFail, water, nearestIdx : int;
		var nearestD, dzMax, rad : float;
		var ignoreObstacles, clear : bool;
		var swimCost, wadeCost : float;
		var swimCells : int;

		t0 = theGame.GetEngineTimeAsSeconds();
		// water: avoided unless the walk explores (swim x8, wade x2), or there is no dry way
		swimCost = 8.0;
		wadeCost = 2.0;
		if( parent.walkStyle == 3 )
		{
			swimCost = 1.5;
			wadeCost = 1.0;
		}

		// mode 0: strict; 1: through closed doors; 2: also steeper steps (3 m: ledges Geralt
		// climbs) and thinner clearance; 3: no line test at door frames and thresholds.
		// The looser modes only bend the rules within 2 m of a door: ignoring obstacles everywhere
		// routed through fences, and re-plans walked into the same fenced garden (tavern, 2026-11-29).
		ignoreObstacles = false;
		dzMax = 1.5;
		rad = 0.3;
		if( mode >= 2 )
		{
			// interior door frames fail the full-width test when the 1 m grid sits off-centre in
			// them (tavern back room, 2026-11-29); WallCost still keeps routes off tight gaps
			dzMax = 3.0;
			rad = 0.15;
		}

		nearestD = 100000.0;
		nearestIdx = -1;
		parent.lastPlanPartial = false;
		world = theGame.GetWorld();
		path.Clear();
		cell = 1.0;
		cap = 70.0;
		if( VecDistance2D( start, goal ) > 120.0 && !thePlayer.IsInInterior() )
		{
			cell = 2.0;
			cap = 140.0;
		}
		half = MaxF( AbsF( goal.X - start.X ), AbsF( goal.Y - start.Y ) ) * 0.5 + 16.0;
		center = ( start + goal ) * 0.5;
		if( half > cap )
		{
			// far goal: the grid would be centred halfway there with Geralt off its edge;
			// centre it ahead of him instead (partial routes cover the rest)
			half = cap;
			center = start + ( cap - 20.0 ) * VecNormalize2D( goal - start );
		}
		minX = center.X - half;
		minY = center.Y - half;
		w = CeilF( 2.0 * half / cell ) + 1;
		n = w * w;
		PlanGrid( n );
		if( mode >= 1 )
			FindDoors( half * 1.5 );

		cx = Clamp( FloorF( ( start.X - minX ) / cell + 0.5 ), 0, w - 1 );
		cy = Clamp( FloorF( ( start.Y - minY ) / cell + 0.5 ), 0, w - 1 );
		startIdx = cy * w + cx;
		PlanTouch( startIdx );
		pZ[startIdx] = start.Z;
		if( thePlayer.IsSwimming() || thePlayer.IsDiving() )
			pFlags[startIdx] = 1;
		pG[startIdx] = 0;
		pSt[startIdx] = 1;
		HeapPush( startIdx, 0 );
		goalIdx = -1;

		while( goalIdx < 0 && expanded < 12000 )
		{
			cur = HeapPop();
			if( cur < 0 )
				break;
			if( pSt[cur] == 2 )
				continue;		// an older heap entry for a cell already settled
			pSt[cur] = 2;
			expanded += 1;
			if( expanded % 150 == 0 )
				SleepOneFrame();		// ~150 cells a frame: the frame pauses, not the search, set the pace

			cx = cur % w;
			cy = cur / w;
			cpos = Vector( minX + cx * cell, minY + cy * cell, pZ[cur] );
			if( cur == startIdx )
				cpos = start;
			if( VecDistance2D( cpos, goal ) < nearestD )
			{
				nearestD = VecDistance2D( cpos, goal );
				nearest = cpos;
				nearestIdx = cur;
			}
			// on water the goal may be below (underwater containers, sunken places): above it counts
			if( VecDistance2D( cpos, goal ) <= range + cell && ( AbsF( cpos.Z - goal.Z ) < 3.0 || pFlags[cur] == 1 ) )
			{
				goalIdx = cur;
				break;
			}

			for( ox = -1; ox <= 1; ox += 1 )
			{
				for( oy = -1; oy <= 1; oy += 1 )
				{
					nx = cx + ox;
					ny = cy + oy;
					if( ( ox == 0 && oy == 0 ) || nx < 0 || ny < 0 || nx >= w || ny >= w )
						continue;
					ni = ny * w + nx;
					PlanTouch( ni );
					if( pSt[ni] >= 2 )
						continue;
					npos = Vector( minX + nx * cell, minY + ny * cell, cpos.Z );
					if( pSt[ni] == 0 )
					{
						// Deep water is swum on the surface. Lakebeds have no navmesh, so
						// "no floor" plus deep water also counts as swimmable.
						pFlags[ni] = 0;
						if( world.NavigationComputeZ( npos, cpos.Z - dzMax, cpos.Z + dzMax, z ) )
						{
							npos.Z = z;
							wl = world.GetWaterLevel( npos );
							if( wl > z + 1.0 )
							{
								pFlags[ni] = 1;
								z = wl;
								water += 1;
							}
							else if( wl > z + 0.3 )
								pFlags[ni] = 2;
						}
						else
						{
							wl = world.GetWaterLevel( npos );
							if( world.GetWaterDepth( npos, true ) > 1.0 && AbsF( wl - cpos.Z ) < 3.0 )
							{
								pFlags[ni] = 1;
								z = wl;
								water += 1;
							}
							else
							{
								pSt[ni] = 3;
								noFloor += 1;
								continue;
							}
						}
						pZ[ni] = z;
					}
					npos.Z = pZ[ni];
					if( parent.stuckSpots.Size() > 0 && NearStuckLine( npos, npos ) )
					{
						lineFail += 1;
						continue;
					}
					// open water has no navmesh to line-test against
					if( pFlags[ni] != 1 && pFlags[cur] != 1 && !EdgeClear( world, cpos, npos, rad, mode ) )
					{
						lineFail += 1;
						continue;
					}
					ng = pG[cur] + VecDistance( cpos, npos ) * WallCost( world, ni, npos );
					if( pFlags[ni] == 1 || pFlags[cur] == 1 )
						ng = pG[cur] + swimCost * VecDistance( cpos, npos );	// prefer land and bridges
					else if( pFlags[ni] == 2 )
						ng = pG[cur] + wadeCost * VecDistance( cpos, npos );
					if( ng < pG[ni] )
					{
						pG[ni] = ng;
						pPar[ni] = cur;
						pSt[ni] = 1;
						HeapPush( ni, ng + 1.3 * VecDistance2D( npos, goal ) );
					}
				}
			}
		}
		parent.planExpanded = expanded;
		parent.planSecs = theGame.GetEngineTimeAsSeconds() - t0;

		parent.planLog = "noFloor=" + IntToString( noFloor ) + " water=" + IntToString( water ) + " lineFail=" + IntToString( lineFail )
			+ " nearest=" + FloatToStringPrec( nearestD, 1 ) + "m at dz=" + FloatToStringPrec( nearest.Z - start.Z, 1 )
			+ " goalDz=" + FloatToStringPrec( goal.Z - start.Z, 1 ) + " " + ProbeAhead( world, nearest, goal );
		parent.NPLog( "path", "expanded=" + IntToString( expanded ) + " found=" + NPBool( goalIdx >= 0 ) + " mode=" + IntToString( mode )
			+ " cell=" + FloatToStringPrec( cell, 0 ) + " secs=" + FloatToStringPrec( parent.planSecs, 2 ) + " " + parent.planLog );
		// goal beyond the searched area (or cut off): settle for the reachable spot nearest it,
		// if that gets us at least 10 m closer; the caller walks there and plans again
		if( goalIdx < 0 && parent.planPartialOK && nearestIdx >= 0 && VecDistance2D( start, goal ) - nearestD > 10.0 )
		{
			goalIdx = nearestIdx;
			parent.lastPlanPartial = true;
		}
		if( goalIdx < 0 )
			return false;
		if( goalIdx == startIdx )
			return true;	// already within range: empty route

		// goal back to start, then reversed
		i = goalIdx;
		while( i >= 0 && i != startIdx )
		{
			nodes.PushBack( i );
			i = pPar[i];
		}
		raw.PushBack( start );
		rawSwim.PushBack( pFlags[startIdx] == 1 );
		for( k = nodes.Size() - 1; k >= 0; k -= 1 )
		{
			i = nodes[k];
			raw.PushBack( Vector( minX + ( i % w ) * cell, minY + ( i / w ) * cell, pZ[i] ) );
			rawSwim.PushBack( pFlags[i] == 1 );
			if( pFlags[i] == 1 )
				swimCells += 1;
		}
		if( swimCells > 2 && parent.walkStyle != 3 && !parent.swimWarned )
		{
			parent.swimWarned = true;
			parent.Notify( "No dry way found: this route swims about " + IntToString( FloorF( swimCells * cell ) ) + " m" );
		}

		// keep only the corners: from each kept point, jump to the farthest one in clear sight
		i = 0;
		while( i < raw.Size() - 1 )
		{
			// Geralt is ~0.4 m wide each side; ignoring obstacles here cut corners through barrels.
			// A stretch that is all open water is clear (no navmesh there to test).
			j = raw.Size() - 1;
			clear = false;
			while( j > i + 1 && !clear )
			{
				clear = world.NavigationLineTest( raw[i], raw[j], 0.45, ignoreObstacles ) && !NearStuckLine( raw[i], raw[j] );
				if( !clear )
				{
					clear = true;
					for( k = i; k <= j; k += 1 )
					{
						if( !rawSwim[k] )
							clear = false;
					}
				}
				if( !clear )
					j -= 1;
			}
			path.PushBack( raw[j] );
			i = j;
		}
		return true;
	}

	// Cost factor for walking through a cell: 1 in the open, up to 3 hugging a wall or prop, so routes
	// keep to the middle of paths and take wide doorways over cluttered gaps (the tavern's back door
	// passed every line test yet blocked Geralt, 2026-11-29). Measured once per cell per plan.
	function WallCost( world : CWorld, i : int, p : Vector ) : float
	{
		var hit : Vector;
		var clr : float;

		if( pClr[i] < 0 )
		{
			clr = world.NavigationClosestObstacleToCircle( p, 1.2, hit );
			if( clr < 0 || clr > 1.2 )
				clr = 1.2;		// nothing within reach
			pClr[i] = clr;
		}
		return 1.0 + 2.0 * ( 1.2 - pClr[i] ) / 1.2;
	}

	private var doorPos : array< Vector >;		// doors around this plan (the looser modes bend rules there)
	private var guideFails : array< Vector >;	// goals the guide couldn't reach this walk: don't ask again
	private var guideWhy : string;		// why the guide gave up last: no start, no meet, stalled, timeout
	private var escaped : bool;		// stepped out of a dead end once this walk
	private var doorTried : bool;		// went to the door (overlap version) once this walk

	function FindDoors( range : float )
	{
		var ents : array< CGameplayEntity >;
		var d : CDoorComponent;
		var i : int;

		doorPos.Clear();
		FindGameplayEntitiesInRange( ents, thePlayer, MinF( range, 150.0 ), 300 );
		for( i = 0; i < ents.Size(); i += 1 )
		{
			d = (CDoorComponent)ents[i].GetComponentByClassName( 'CDoorComponent' );
			if( d && !d.IsLocked() )
				doorPos.PushBack( ents[i].GetWorldPosition() );
		}
	}

	function NearDoor( p : Vector ) : bool
	{
		var k : int;

		for( k = 0; k < doorPos.Size(); k += 1 )
		{
			if( VecDistance2D( p, doorPos[k] ) < 2.0 && AbsF( p.Z - doorPos[k].Z ) < 2.5 )
				return true;
		}
		return false;
	}

	// Can Geralt step from a to b? Strictly everywhere; at doors the looser modes let a closed door
	// (mode 1+) or a failing door frame (mode 3) through.
	function EdgeClear( world : CWorld, a : Vector, b : Vector, rad : float, mode : int ) : bool
	{
		if( world.NavigationLineTest( a, b, rad, false ) )
			return true;
		if( mode == 0 || !NearDoor( b ) )
			return false;
		if( mode == 3 )
			return true;
		return world.NavigationLineTest( a, b, rad, true );
	}

	// True if the segment a-b passes within 1.2 m of a spot this walk got stuck at.
	function NearStuckLine( a : Vector, b : Vector ) : bool
	{
		var k : int;
		var ab, ap, c : Vector;
		var t, len2 : float;

		ab = b - a;
		ab.Z = 0;
		len2 = ab.X * ab.X + ab.Y * ab.Y;
		for( k = 0; k < parent.stuckSpots.Size(); k += 1 )
		{
			ap = parent.stuckSpots[k] - a;
			t = 0;
			if( len2 > 0.0001 )
				t = ClampF( ( ap.X * ab.X + ap.Y * ab.Y ) / len2, 0.0, 1.0 );
			c = a + ab * t;
			if( VecDistance2D( c, parent.stuckSpots[k] ) < 1.2 && AbsF( c.Z - parent.stuckSpots[k].Z ) < 2.0 )
				return true;
		}
		return false;
	}

	// ---- search storage for PlanPath, kept between plans
	private var pG, pZ, pClr : array< float >;
	private var pPar, pSt, pFlags, pStamp : array< int >;	// pSt: 0 unseen, 1 open, 2 closed, 3 no floor; pFlags: 1 swim, 2 wade
	private var hCell : array< int >;		// open list: binary min-heap on hF
	private var hF : array< float >;
	private var planGen : int;

	function PlanGrid( n : int )
	{
		while( pG.Size() < n )
		{
			pG.PushBack( 0.0 );
			pZ.PushBack( 0.0 );
			pClr.PushBack( -1.0 );
			pPar.PushBack( -1 );
			pSt.PushBack( 0 );
			pFlags.PushBack( 0 );
			pStamp.PushBack( -1 );
		}
		planGen += 1;
		hCell.Clear();
		hF.Clear();
	}

	// First touch of a cell in this plan: reset it.
	function PlanTouch( i : int )
	{
		if( pStamp[i] == planGen )
			return;
		pStamp[i] = planGen;
		pG[i] = 1000000.0;
		pZ[i] = 0.0;
		pClr[i] = -1.0;		// clearance not measured yet
		pPar[i] = -1;
		pSt[i] = 0;
		pFlags[i] = 0;
	}

	function HeapPush( c : int, f : float )
	{
		var k, p, tc : int;
		var tf : float;

		hCell.PushBack( c );
		hF.PushBack( f );
		k = hCell.Size() - 1;
		while( k > 0 )
		{
			p = ( k - 1 ) / 2;
			if( hF[p] <= hF[k] )
				break;
			tc = hCell[p];
			tf = hF[p];
			hCell[p] = hCell[k];
			hF[p] = hF[k];
			hCell[k] = tc;
			hF[k] = tf;
			k = p;
		}
	}

	// The cheapest open cell, -1 when the heap is empty.
	function HeapPop() : int
	{
		var top, last, k, l, r, m, tc, cnt : int;
		var tf : float;
		var done : bool;

		if( hCell.Size() == 0 )
			return -1;
		top = hCell[0];
		last = hCell.Size() - 1;
		hCell[0] = hCell[last];
		hF[0] = hF[last];
		hCell.Erase( last );
		hF.Erase( last );
		cnt = hCell.Size();
		k = 0;
		while( !done )
		{
			l = 2 * k + 1;
			r = l + 1;
			m = k;
			if( l < cnt && hF[l] < hF[m] )
				m = l;
			if( r < cnt && hF[r] < hF[m] )
				m = r;
			if( m == k )
				done = true;
			else
			{
				tc = hCell[m];
				tf = hF[m];
				hCell[m] = hCell[k];
				hF[m] = hF[k];
				hCell[k] = tc;
				hF[k] = tf;
				k = m;
			}
		}
		return top;
	}

	// Diagnostic: from the closest explored point, step 1 m at a time toward the goal and
	// say where floor stops (F = floor found, - = none within +-3 m) and where lines break (|).
	function ProbeAhead( world : CWorld, from : Vector, goal : Vector ) : string
	{
		var dir, a, b : Vector;
		var k : int;
		var z : float;
		var text : string;

		dir = VecNormalize2D( goal - from );
		a = from;
		text = "ahead:";
		for( k = 1; k <= 8; k += 1 )
		{
			b = from + (float)k * dir;
			if( world.NavigationComputeZ( b, from.Z - 3.0, from.Z + 3.0, z ) )
			{
				b.Z = z;
				if( world.NavigationLineTest( a, b, 0.3, true ) )
					text += "F";
				else
					text += "|F";
				text += FloatToStringPrec( z - from.Z, 1 ) + " ";
				a = b;
			}
			else
				text += "- ";
		}
		return text;
	}

}

// Opens the game's loot window once Geralt stands at the container.
state NeuroProbe_Loot in CNeuroProbe
{
	event OnEnterState( prevStateName : name )
	{
		super.OnEnterState( prevStateName );
		LootEntry();
	}

	entry function LootEntry()
	{
		var c : W3Container;
		var popup : CR4LootPopup;
		var me, there : Vector;
		var text : string;

		c = parent.lootTarget;
		parent.lootTarget = NULL;
		me = thePlayer.GetWorldPosition();
		if( c )
			there = c.GetWorldPosition();
		if( !c )
		{
			parent.Notify( "loot: the container is gone" );
		}
		else if( parent.UnderwaterDepth( there ) > 0 && ( thePlayer.IsSwimming() || thePlayer.IsDiving() ) && VecDistance2D( me, there ) <= 8.0 )
		{
			// only when Geralt is actually swimming (shallow containers are looted standing up);
			// the dive closes the last few metres itself (the swim stopped 3.3 m off a chest)
			parent.diveLoot = c;
			parent.diveMode = 1;
			parent.GotoState( 'NeuroProbe_Dive' );
			return;
		}
		else if( VecDistance2D( me, there ) > 3.0 )
		{
			parent.Notify( "loot: couldn't reach " + parent.ContainerName( c ) + " (" + FloatToStringPrec( VecDistance2D( me, there ), 1 ) + " m away, height " + FloatToStringPrec( there.Z - me.Z, 1 ) + " m)" );
		}
		else if( parent.sweepOn && (W3Herb)c )
		{
			// sweep: herbs go straight into the bag, no window flashing for every plant
			parent.SweepTally( c );
			c.TakeAllItems();
			Sleep( 0.3 );
		}
		else
		{
			c.ShowLoot();
			Sleep( 0.5 );
			popup = parent.GetLootPopup();
			if( !popup )
			{
				parent.Notify( "loot: the loot window didn't open" );
			}
			else if( parent.sweepOn )
			{
				// sweep: chat sees the window for a moment, then everything is taken
				parent.SweepTally( c );
				Sleep( 1.2 );
				popup = parent.GetLootPopup();
				if( popup )
					popup.OnPopupTakeAllItems();
				Sleep( 0.3 );
				popup = parent.GetLootPopup();
				if( popup )
					popup.OnCloseLootWindow();
			}
			else
			{
				text = parent.ContainerName( c );
				if( parent.IsStealable( c ) )
					text += " [Steal: taking anything is theft]";
				parent.Notify( text + "<br>" + popup.NeuroItems() + "take_all, take(n) or close_loot" );
			}
		}
		parent.GotoState( 'NeuroProbe_Idle' );
	}
}

// Diving: dive to a container and loot it (mode 1), dive down here (2) or surface (3).
// Horizontal steering is the virtual stick; up/down is the dive pitch the hook applies.
// Air is watched the whole time: below 25 % Geralt surfaces, closing a loot window if needed.
state NeuroProbe_Dive in CNeuroProbe
{
	event OnEnterState( prevStateName : name )
	{
		super.OnEnterState( prevStateName );
		DiveEntry();
	}

	entry function DiveEntry()
	{
		var c : W3Container;
		var popup : CR4LootPopup;
		var me, target : Vector;
		var ok : bool;
		var t0, depth : float;
		var text : string;

		c = parent.diveLoot;
		parent.diveLoot = NULL;
		me = thePlayer.GetWorldPosition();
		if( parent.diveMode == 3 )
		{
			Surface();
			parent.Notify( "Surfaced" );
		}
		else if( !thePlayer.IsSwimming() && !thePlayer.IsDiving() )
		{
			parent.Notify( "dive: Geralt isn't in deep water" );
		}
		else
		{
			if( c )
				target = c.GetWorldPosition();
			else
			{
				depth = theGame.GetWorld().GetWaterDepth( me, true );
				target = me;
				target.Z = theGame.GetWorld().GetWaterLevel( me ) - depth + 1.0;	// 1 m above the bottom
			}
			ok = DiveTo( target, 1.8 );
			if( c && ok )
			{
				c.ShowLoot();
				Sleep( 0.5 );
				popup = parent.GetLootPopup();
				if( !popup )
					parent.Notify( "loot: the loot window didn't open" );
				else
				{
					text = parent.ContainerName( c ) + " (underwater, " + FloatToStringPrec( thePlayer.GetStatPercents( BCS_Air ) * 100.0, 0 ) + "% air)";
					parent.Notify( text + "<br>" + popup.NeuroItems() + "take_all, take(n) or close_loot" );
					// keep an eye on air while Neuro decides
					t0 = parent.Now();
					while( parent.GetLootPopup() && parent.GetLootPopup().NeuroCount() > 0 && parent.Now() - t0 < 60.0 )
					{
						if( thePlayer.GetStatPercents( BCS_Air ) < 0.25 )
						{
							parent.GetLootPopup().OnCloseLootWindow();
							parent.Notify( "Low on air: closed the loot window, surfacing" );
						}
						Sleep( 0.25 );
					}
				}
				Surface();
			}
			else if( c )
			{
				parent.Notify( "Couldn't dive to " + parent.ContainerName( c ) );
				Surface();
			}
			else
			{
				parent.Notify( "Diving, " + FloatToStringPrec( depth, 1 ) + " m of water here. neuro_surface to come up" );
				// hold the depth (Geralt floats up when nothing pushes him down) until told to
				// surface (neuro_surface ends this state) or air runs low
				parent.diveActive = true;
				while( thePlayer.IsDiving() && thePlayer.GetStatPercents( BCS_Air ) >= 0.25 )
				{
					me = thePlayer.GetWorldPosition();
					parent.divePitchCmd = 0;
					if( me.Z > target.Z + 0.5 )
						parent.divePitchCmd = -1.0;
					Sleep( 0.25 );
				}
				parent.divePitchCmd = 0;
				parent.diveActive = false;
				if( thePlayer.IsDiving() )
				{
					parent.Notify( "Low on air, surfacing" );
					Surface();
				}
			}
		}
		parent.GotoState( 'NeuroProbe_Idle' );
	}

	latent function DiveTo( target : Vector, range : float ) : bool
	{
		var pos, aim : Vector;
		var t0 : float;
		var ok, done : bool;
		var k, vi : int;
		var vpm : CVolumePathManager;
		var vpath : array< Vector >;

		t0 = parent.Now();
		// what the dive key does while swimming; it fails near the game's 1.95 m minimum
		// (one attempt at 2.0 m of water did nothing), so try a few times
		for( k = 0; k < 3 && !thePlayer.IsDiving(); k += 1 )
		{
			thePlayer.OnDive();
			Sleep( 1.2 );
		}
		if( !thePlayer.IsDiving() )
		{
			parent.Notify( "Couldn't start a dive here (" + FloatToStringPrec( theGame.GetWorld().GetWaterDepth( thePlayer.GetWorldPosition(), true ), 1 ) + " m of water)" );
			return false;
		}
		// the 3D route the game's swimming monsters use: around rocks, wrecks, through cave mouths
		vpm = theGame.GetVolumePathManager();
		if( vpm.IsPathfindingNeeded( thePlayer.GetWorldPosition(), target ) )
		{
			if( !vpm.GetPath( thePlayer.GetWorldPosition(), target, vpath ) )
				vpath.Clear();
		}
		parent.diveActive = true;
		parent.steerActive = true;
		while( !done )
		{
			pos = thePlayer.GetWorldPosition();
			if( VecDistance( pos, target ) <= range )
			{
				ok = true;
				done = true;
			}
			else if( thePlayer.GetStatPercents( BCS_Air ) < 0.25 )
			{
				parent.Notify( "Low on air, surfacing" );
				done = true;
			}
			else if( parent.Now() - t0 > 40.0 || !parent.steerActive )
			{
				done = true;
			}
			else
			{
				while( vi < vpath.Size() - 1 && VecDistance( pos, vpath[vi] ) <= 1.2 )
					vi += 1;
				aim = target;
				if( vi < vpath.Size() - 1 )
					aim = vpath[vi];
				parent.divePitchCmd = 0;
				if( aim.Z < pos.Z - 0.6 )
					parent.divePitchCmd = -1.0;
				else if( aim.Z > pos.Z + 0.6 )
					parent.divePitchCmd = 1.0;
				parent.steerHeading = VecHeading( aim - pos );
				parent.steerSpeed = 0;
				if( VecDistance2D( pos, aim ) > 0.8 )
					parent.steerSpeed = 1.0;
				Sleep( 0.1 );
			}
		}
		parent.steerActive = false;
		parent.steerSpeed = 0;
		parent.divePitchCmd = 0;
		return ok;
	}

	latent function Surface()
	{
		var t0 : float;

		t0 = parent.Now();
		parent.diveActive = true;
		parent.divePitchCmd = 1.0;
		while( thePlayer.IsDiving() && parent.Now() - t0 < 20.0 )
			Sleep( 0.2 );
		parent.diveActive = false;
		parent.divePitchCmd = 0;
	}
}

// Tells us whether engine time (our log timestamps) follows the slow-mo or real time.
// Draw, close in by steering straight at the enemy (re-aimed every 0.1 s, they move), swing.
state NeuroProbe_Fight in CNeuroProbe
{
	event OnEnterState( prevStateName : name )
	{
		super.OnEnterState( prevStateName );
		FightEntry();
	}

	entry function FightEntry()
	{
		var enemy, nextEnemy : CActor;
		var hp0, hpStart, hpLast, lastDrop, lastDodge : float;
		var dodgeSide, waited : float;
		var reached, nudged, going, flyTold, downTold : bool;
		var label : string;
		var misses : int;

		enemy = parent.fightTarget;
		if( !enemy || !enemy.IsAlive() )
		{
			parent.fightTarget = NULL;
			parent.GotoState( 'NeuroProbe_Idle' );
			return;
		}
		parent.steerCancelled = false;
		reached = true;
		going = true;
		dodgeSide = 1.0;
		while( going )
		{
			label = parent.Label( enemy );
			hp0 = enemy.GetHealthPercents();
			hpStart = hp0;
			hpLast = hp0;
			lastDrop = parent.Now();
			nudged = false;
			flyTold = false;
			downTold = false;		// per target: a new target starts fresh
			misses = 0;
			if( parent.DrawFor( enemy ) )
				Sleep( 1.0 );

			while( enemy.IsAlive() && thePlayer.IsAlive() && !parent.steerCancelled )
			{
				// knocked down (Aard, a heavy blow): once per knockdown, again after it stands up
				if( enemy.HasBuff( EET_Knockdown ) || enemy.HasBuff( EET_HeavyKnockdown ) )
				{
					if( !downTold )
					{
						downTold = true;
						parent.Notify( label + " knocked down: free hits now" );
					}
				}
				else
					downTold = false;
				// no sign chosen for the stance: tell her when one is ready (her call which), at most every 8 s
				if( parent.fightStance != 2 && !parent.stanceSign && SignReady() && thePlayer.GetStatPercents( BCS_Stamina ) >= 0.99
					&& parent.Now() - parent.lastStaminaCue > 8.0 )
				{
					parent.lastStaminaCue = parent.Now();
					parent.Notify( "Stamina full: a sign is ready (equipped " + parent.SignText( GetWitcherPlayer().GetEquippedSign() ) + "). sign(...) to cast one", false, 'stamina' );
				}
				// a sign or potion is playing: don't cancel it with a swing
				if( parent.Now() < parent.fightPauseUntil )
					Sleep( 0.1 );
				else if( parent.IsFlyingActor( enemy ) )
				{
					// can't swing at it: bolt it down, or wait for it to land
					if( !flyTold )
					{
						flyTold = true;
						if( parent.HasCrossbow() )
							parent.Notify( label + " is flying: shooting it down with the crossbow" );
						else
							parent.Notify( label + " is flying and Geralt has no crossbow: waiting for it to land (Aard can knock it down)" );
					}
					if( !parent.ShootAt( enemy ) )
						Sleep( 0.5 );
					lastDrop = parent.Now();
				}
				else if( parent.fightStance == 2 && SignReady() )
				{
					// signs stance: keep some room, then the equipped sign whenever stamina allows
					if( VecDistance2D( thePlayer.GetWorldPosition(), enemy.GetWorldPosition() ) < 3.0 )
					{
						FightDodge( enemy, 180.0 );
						Sleep( 0.6 );
					}
					parent.AimAt( enemy );
					thePlayer.SetupCombatAction( EBAT_CastSign, BS_Pressed );
					parent.headingOverride = false;
					Sleep( 1.2 );
					lastDrop = parent.Now();
				}
				else if( parent.fightStance != 2 && parent.stanceSign && SignReady()
					&& VecDistance2D( thePlayer.GetWorldPosition(), enemy.GetWorldPosition() ) < 6.0 )
				{
					// her chosen sign, when stamina allows: aggressive casts it up close, defensive steps
					// back first so the cast isn't interrupted
					if( parent.fightStance == 1 && VecDistance2D( thePlayer.GetWorldPosition(), enemy.GetWorldPosition() ) < 3.5 )
					{
						FightDodge( enemy, 180.0 );
						Sleep( 0.6 );
					}
					parent.AimAt( enemy );
					thePlayer.SetupCombatAction( EBAT_CastSign, BS_Pressed );
					parent.headingOverride = false;
					parent.Notify( "Cast " + parent.SignText( GetWitcherPlayer().GetEquippedSign() ) + " at " + parent.Label( enemy ) + " (stance sign)" );
					Sleep( 1.2 );
					lastDrop = parent.Now();
				}
				else if( parent.fightStance == 1 && parent.lastWindNpc == enemy && parent.Now() - parent.lastWindAt < 0.8
					&& parent.Now() - lastDodge > 1.5 && !parent.IsCiri() )
				{
					// defensive stance: its attack is coming, step aside (alternating sides, not every time:
					// a 1.5 s cooldown, so it's a human-ish reflex, not frame-perfect)
					dodgeSide = -dodgeSide;
					FightDodge( enemy, 90.0 * dodgeSide );
					lastDodge = parent.Now();
					Sleep( 0.6 );
				}
				else
				{
					reached = CloseIn( enemy, 2.5, 6.0 );
					if( !reached )
					{
						// a wolf backing off or circling isn't out of reach: chase a close one again
						misses += 1;
						if( misses < 3 && enemy.IsAlive() && !parent.steerCancelled
							&& VecDistance2D( thePlayer.GetWorldPosition(), enemy.GetWorldPosition() ) < 10.0 )
						{
							reached = true;
							continue;
						}
						break;
					}
					misses = 0;
					parent.AimAt( enemy );
					// defensive and signs stances swing light only (quick recovery)
					if( parent.fightHeavy && parent.fightStance == 0 )
						thePlayer.SetupCombatAction( EBAT_HeavyAttack, BS_Released );
					else
						thePlayer.SetupCombatAction( EBAT_LightAttack, BS_Pressed );
					parent.headingOverride = false;
					if( parent.fightHeavy && parent.fightStance == 0 )
						Sleep( 1.4 );
					else if( parent.fightStance == 1 )
					{
						// defensive: watch for its attack while the swing plays (a 0.75 s blind wait made the
						// dodge late: a wolf's lunge landed first); the next tick dodges
						for( waited = 0; waited < 0.75; waited += 0.05 )
						{
							Sleep( 0.05 );
							if( parent.lastWindNpc == enemy && parent.Now() - parent.lastWindAt < 0.3 && parent.Now() - lastDodge > 1.5 )
								break;
						}
					}
					else
						Sleep( 0.75 );

					// nudge once if 15 real seconds of swinging did nothing
					if( enemy.GetHealthPercents() < hpLast - 0.005 )
					{
						hpLast = enemy.GetHealthPercents();
						lastDrop = parent.Now();
					}
					else if( !nudged && enemy.IsAlive() && parent.Now() - lastDrop > 15.0 )
					{
						nudged = true;
						parent.Notify( "Attacks aren't hurting " + label + " (HP stuck at " + parent.Pct( hpLast ) + "). Try signs, the other sword, or neuro_retreat" );
					}
					// progress for Neuro every 25% of the enemy's health
					if( enemy.IsAlive() && enemy.GetHealthPercents() > 0.01 && hp0 - enemy.GetHealthPercents() >= 0.25 )
					{
						hp0 = enemy.GetHealthPercents();
						parent.Notify( label + " down to HP " + parent.Pct( hp0 ) + ". Geralt HP " + parent.Pct( thePlayer.GetStatPercents( BCS_Vitality ) ) );
					}
				}
			}

			going = false;
			if( !enemy.IsAlive() )
			{
				parent.runStreak = 0;
				parent.OnEnemyKilled( enemy );
				nextEnemy = NULL;
				if( !parent.autoNextOff && thePlayer.IsAlive() && !parent.steerCancelled )
					nextEnemy = parent.NearestAttacker( 20.0, enemy );
				if( nextEnemy )
				{
					parent.Notify( label + " is dead." + parent.KillMoment( enemy ) + " Now fighting next target: " + parent.Label( nextEnemy ) + ". Enemies left:<br>" + parent.EnemiesText( 30.0 ) );
					enemy = nextEnemy;
					parent.fightTarget = nextEnemy;
					going = true;
				}
				else
					parent.Notify( label + " is dead." + parent.KillMoment( enemy ) + " Enemies left:<br>" + parent.EnemiesText( 30.0 ) );
			}
			else if( !reached )
				parent.Notify( "Couldn't reach " + label + " (" + FloatToStringPrec( VecDistance2D( thePlayer.GetWorldPosition(), enemy.GetWorldPosition() ), 1 ) + " m away)" + parent.UnreachHint( enemy ) );
			else if( thePlayer.IsAlive() )
				parent.Notify( "Stopped attacking " + label + ": HP " + parent.Pct( hpStart ) + " -> " + parent.Pct( enemy.GetHealthPercents() ) );
		}
		parent.fightTarget = NULL;
		parent.GotoState( 'NeuroProbe_Idle' );
	}

	// The equipped sign can go now (Geralt, stamina enough).
	function SignReady() : bool
	{
		var witcher : W3PlayerWitcher;

		if( parent.IsCiri() )
			return false;
		witcher = GetWitcherPlayer();
		if( !witcher )
			return false;
		return thePlayer.HasStaminaToUseSkill( SignEnumToSkillEnum( witcher.GetEquippedSign() ), false );
	}

	// A dodge relative to the enemy (90 = to its left, -90 right, 180 back), inside the fight loop. (Evade
	// stops the fight state, so it can't be used from here.)
	function FightDodge( enemy : CActor, offset : float )
	{
		var player : CR4Player;
		var h : float;

		h = AngleNormalize180( VecHeading( enemy.GetWorldPosition() - thePlayer.GetWorldPosition() ) + offset );
		player = thePlayer;
		player.rawPlayerHeading = h;
		parent.overrideHeading = h;
		parent.headingOverride = true;
		GetWitcherPlayer().EvadePressed( EBAT_Dodge );
		parent.headingOverride = false;
	}

	latent function CloseIn( enemy : CActor, reach : float, maxSecs : float ) : bool
	{
		var spent, d : float;
		var toE : Vector;

		// timed in game seconds (one Sleep step each): wind-up slow-mo must not eat the budget
		d = VecDistance2D( thePlayer.GetWorldPosition(), enemy.GetWorldPosition() );
		while( d > reach )
		{
			if( !enemy.IsAlive() || parent.steerCancelled || spent > maxSecs )
			{
				parent.steerActive = false;
				parent.steerSpeed = 0;
				return false;
			}
			toE = enemy.GetWorldPosition() - thePlayer.GetWorldPosition();
			parent.steerHeading = VecHeading( toE );
			parent.steerSpeed = 1.0;
			parent.steerActive = true;
			Sleep( 0.1 );
			spent += 0.1;
			d = VecDistance2D( thePlayer.GetWorldPosition(), enemy.GetWorldPosition() );
		}
		parent.steerActive = false;
		parent.steerSpeed = 0;
		return true;
	}
}

// Wiggle free like Skyrim's spin trick: jump, back off, sidestep both ways, circle, then retry
// the walk that failed.
state NeuroProbe_Unstuck in CNeuroProbe
{
	event OnEnterState( prevStateName : name )
	{
		super.OnEnterState( prevStateName );
		UnstuckEntry();
	}

	entry function UnstuckEntry()
	{
		var h, moved : float;
		var i : int;
		var start : Vector;

		start = thePlayer.GetWorldPosition();
		h = parent.steerHeading;
		parent.steerCancelled = false;
		parent.Jump();
		Sleep( 0.8 );
		Steer( h + 180.0, 0.8 );
		Steer( h + 90.0, 0.7 );
		parent.Jump();
		Sleep( 0.6 );
		Steer( h - 90.0, 1.2 );
		for( i = 0; i < 8; i += 1 )
			Steer( h + 45.0 * (float)i, 0.25 );
		parent.steerActive = false;
		parent.steerSpeed = 0;
		moved = VecDistance2D( start, thePlayer.GetWorldPosition() );
		if( parent.lastWalkFailed && !parent.steerCancelled && parent.walkRange > 0 )
		{
			parent.Notify( "Wiggled " + FloatToStringPrec( moved, 1 ) + " m, retrying the walk to " + parent.walkLabel );
			parent.StartPathWalk( parent.walkTarget, parent.walkRange, parent.walkLabel );
			return;
		}
		parent.Notify( "Wiggled " + FloatToStringPrec( moved, 1 ) + " m" );
		parent.GotoState( 'NeuroProbe_Idle' );
	}

	latent function Steer( heading : float, secs : float )
	{
		if( parent.steerCancelled )
			return;
		parent.steerHeading = heading;
		parent.steerSpeed = 1.0;
		parent.steerActive = true;
		Sleep( secs );
		parent.steerActive = false;
	}
}

state NeuroProbe_Clock in CNeuroProbe
{
	event OnEnterState( prevStateName : name )
	{
		super.OnEnterState( prevStateName );
		ClockEntry();
	}

	entry function ClockEntry()
	{
		var t0 : float;

		parent.Notify( "Clock test: start your stopwatch NOW" );
		t0 = parent.Now();
		Sleep( 2.0 );
		parent.NPLog( "clock", "gameSleep=2.0;engineDelta=" + NPF( parent.Now() - t0 ) + ";timescale=" + NPF( theGame.GetTimeScale() ) );
		parent.Notify( "Clock test: STOP stopwatch, note the real seconds" );
		parent.GotoState( 'NeuroProbe_Idle' );
	}
}

// =============================================================================
// Console commands
// =============================================================================

// Commands by topic (the full list was too long for one line). IDs: type the number only (p3 -> neuro_go(3)).
exec function neuro_help( optional topic : name )
{
	var t : string;

	switch( topic )
	{
		case 'move':	t = "neuro_nearby | neuro_walk_to(id) | neuro_walk_name(text) | neuro_walk_ahead | neuro_places | neuro_go(p, style) | neuro_explore | neuro_travel_style(auto|direct|road|explore) | neuro_stop | neuro_unstuck | neuro_dive | neuro_surface | neuro_air | neuro_underwater | neuro_doors"; break;
		case 'combat':	t = "neuro_combat | neuro_threat(n) | neuro_attack(id, heavy) | neuro_auto_next(bool) | neuro_dodge(left|right|forward|back) | neuro_roll(dir) | neuro_guard(bool) | neuro_sign(igni|aard|quen|yrden|axii) | neuro_sign_at(sign, id) | neuro_shoot(id) | neuro_retreat | neuro_draw(steel|silver) | neuro_sheathe | neuro_potions | neuro_drink(n) | neuro_combat_slowmo(f) | neuro_bestiary(name) | as Ciri: neuro_blink(id) | neuro_charge(id)"; break;
		case 'loot':	t = "neuro_containers | neuro_loot(id) | neuro_take_all | neuro_take(n) | neuro_close_loot | neuro_stash_open | neuro_stash(id) | neuro_unstash(id) | neuro_read(id)"; break;
		case 'items':	t = "neuro_inventory(gear|alchemy|ingredients|junk|books|all|name) | neuro_equip(id) | neuro_drop(id, qty) | neuro_repair(id) | neuro_read(id) | neuro_mutagens | neuro_slot_mutagen(id, slot) | neuro_remove_mutagen(slot) | neuro_alchemy | neuro_brew(id)"; break;
		case 'skills':	t = "neuro_skills | neuro_skill_info(id) | neuro_learn(id, slot) | neuro_slot_skill(id, slot) | neuro_show(inventory|skills|alchemy|bestiary|map)"; break;
		case 'travel':	t = "neuro_map(range) | neuro_waypoint(p) | neuro_waypoint_dir(m, dir) | neuro_waypoints | neuro_remove_waypoint(n) | neuro_go_waypoint(n) | neuro_signposts | neuro_fast_travel(n) | neuro_meditate(hours)"; break;
		case 'quests':	t = "neuro_quests | neuro_track(id) | neuro_follow_quest | neuro_board | neuro_take_notice(n) | neuro_senses | neuro_investigate(id) | neuro_follow_trail | neuro_talk(id) | neuro_talk_name(name) | neuro_choices | neuro_choose(n) | neuro_haggle(amount) | neuro_haggle_safe | neuro_tutorial_continue"; break;
		case 'shop':	t = "neuro_shop(filter) | neuro_buy(s, qty) | neuro_sell(id, qty) | neuro_sell_junk | neuro_repair(id)"; break;
		case 'gwent':	t = "neuro_gwent_rules(topic) | neuro_gwent_decks | neuro_gwent_deck(faction) | neuro_gwent_select(faction) | neuro_gwent_add(g) | neuro_gwent_remove(g) | neuro_gwent_leader(g) | neuro_gwent_start | neuro_gwent_board | neuro_gwent_keep | neuro_gwent_play(h, row) | neuro_gwent_decoy(h, b) | neuro_gwent_pass | neuro_gwent_first(bool)"; break;
		case 'system':	t = "neuro_last | neuro_more | neuro_save | neuro_continue | neuro_close_menu | neuro_menu_watchdog(secs) | neuro_menu_tick | neuro_selftest | neuro_slowmo(f) | neuro_clock"; break;
		default:		t = "Help topics: neuro_help(move | combat | loot | items | skills | travel | quests | shop | gwent | system). IDs in lists are typed as plain numbers: p3 -> neuro_go(3), [s4] -> neuro_buy(4)";
	}
	NeuroProbe().Notify( t );
}

// The next 8 lines of the last long list.
exec function neuro_more()
{
	NeuroProbe().Notify( NeuroProbe().MoreText() );
}

// Pick option n of the game's message box (numbers from its announcement).
exec function neuro_popup_choose( n : int )
{
	NeuroProbe().PopupChoose( n );
}

// After dying again and again at the same spot: load the save before the last one.
exec function neuro_load_older()
{
	NeuroProbe().LoadOlder();
}

exec function neuro_save()
{
	NeuroProbe().SaveNow();
}

// On the death screen: reload at the last checkpoint now (it happens by itself after 20 s).
exec function neuro_continue()
{
	var root : CR4MenuBase;

	root = (CR4MenuBase)theGame.GetGuiManager().GetRootMenu();
	if( !root || root.GetMenuName() != 'DeathScreenMenu' )
	{
		NeuroProbe().Notify( "Geralt isn't dead: nothing to continue" );
		return;
	}
	NeuroProbe().ContinueAfterDeath();
}

// Walk to the nearest notice board and read it.
exec function neuro_board()
{
	NeuroProbe().OpenBoard();
}

exec function neuro_take_notice( n : int )
{
	NeuroProbe().TakeNotice( n );
}

// Read a book, letter or note from the inventory (neuro_inventory(books) lists them).
exec function neuro_read( id : int )
{
	NeuroProbe().ReadItem( id );
}

// Witcher senses: list clues within 30 m (red in focus mode).
exec function neuro_senses()
{
	NeuroProbe().Senses();
}

exec function neuro_investigate( id : int )
{
	NeuroProbe().Investigate( id );
}

// Follow footprints / blood / scent with witcher senses, trace by trace, until the trail ends.
exec function neuro_follow_trail()
{
	NeuroProbe().FollowTrail();
}

// Test 1A': run a fixed distance straight ahead (for when the pin is too far).
exec function neuro_walk_ahead( optional metres : float )
{
	var dist : float;

	dist = metres;
	if( dist <= 0 )
		dist = 15.0;
	NeuroProbe().StartLatentWalk( thePlayer.GetWorldPosition() + dist * thePlayer.GetHeadingVector(), "ahead " + FloatToString( dist ) + "m" );
}

// How Geralt fights from now on: aggressive, defensive or signs. Neuro still picks targets and every
// sign, potion and dodge she asks for; the stance only shapes the attack loop.
exec function neuro_stance( style : name, optional sign : name )
{
	var p : CNeuroProbe;
	var witcher : W3PlayerWitcher;
	var t : string;

	p = NeuroProbe();
	if( style == 'defensive' )
		p.fightStance = 1;
	else if( style == 'signs' )
		p.fightStance = 2;
	else
		p.fightStance = 0;
	// a sign with the stance: equipped now (not cast), and aggressive/defensive use it when stamina allows
	p.stanceSign = false;
	witcher = GetWitcherPlayer();
	if( sign != '' && witcher )
	{
		if( sign == 'igni' )			witcher.SetEquippedSign( ST_Igni );
		else if( sign == 'aard' )		witcher.SetEquippedSign( ST_Aard );
		else if( sign == 'quen' )		witcher.SetEquippedSign( ST_Quen );
		else if( sign == 'yrden' )		witcher.SetEquippedSign( ST_Yrden );
		else if( sign == 'axii' )		witcher.SetEquippedSign( ST_Axii );
		p.stanceSign = true;
		t = ", sign " + p.SignText( witcher.GetEquippedSign() ) + " whenever stamina allows";
	}
	p.Notify( "Fighting stance: " + p.StanceText() + t );
}

// Continue the walk a fight interrupted (same goal, person, and talk or loot at the end).
exec function neuro_resume_walk()
{
	var p : CNeuroProbe;
	var goal : Vector;

	p = NeuroProbe();
	if( !p.hasResume )
	{
		p.Notify( "No interrupted walk to continue" );
		return;
	}
	p.hasResume = false;
	goal = p.resumeTarget;
	if( p.resumeEntity )
		goal = p.resumeEntity.GetWorldPosition();
	p.StartPathWalk( goal, p.resumeRange, p.resumeLabel );
	// WalkEntry waits a frame before reading these, like the other callers
	p.walkEntity = p.resumeEntity;
	p.talkTarget = p.resumeTalk;
	p.lootTarget = p.resumeLoot;
}

// List nearby actors with IDs and importance tags (also on Insert).
exec function neuro_nearby( optional range : float )
{
	var r : float;

	r = range;
	if( r <= 0 )
		r = 40.0;
	NeuroProbe().Notify( NeuroProbe().ListNearby( r ) );
}

// Lootable containers, herbs and bodies nearby, with the same IDs as neuro_nearby.
exec function neuro_containers( optional range : float )
{
	var r : float;

	r = range;
	if( r <= 0 )
		r = 20.0;
	NeuroProbe().Notify( NeuroProbe().ListContainers( r ) );
}

// Walk over and open the loot window for container <id>.
exec function neuro_loot( id : int )
{
	NeuroProbe().Loot( id );
}

// Loot every container and body free to take within <radius> m (12 by default, 15 at most), one by one.
exec function neuro_loot_sweep( optional radius : float )
{
	NeuroProbe().StartSweep( radius );
}

// With the loot window open: take everything.
exec function neuro_take_all()
{
	NeuroProbe().TakeFromWindow( -1 );
}

// With the loot window open: take item <n> (numbers from the window list).
exec function neuro_take( n : int )
{
	NeuroProbe().TakeFromWindow( n );
}

// Test helper: list people, then walk to the first one whose name contains <text>.
exec function neuro_walk_name( text : string )
{
	var p : CNeuroProbe;
	var i : int;

	p = NeuroProbe();
	p.ListNearby( 60.0 );
	for( i = 0; i < p.known.Size(); i += 1 )
	{
		if( p.known[i] && StrFindFirst( StrLower( p.known[i].GetDisplayName() ), StrLower( text ) ) >= 0 )
		{
			p.WalkToId( i );
			return;
		}
	}
	p.Notify( "walk_name: nobody called " + text + " nearby" );
}

// Known map places nearby (signposts, "?" spots, notice boards...) with p-IDs.
exec function neuro_places( optional range : float )
{
	var r : float;

	r = range;
	if( r <= 0 )
		r = 300.0;
	NeuroProbe().Notify( NeuroProbe().ListPlaces( r ) );
}

// Walk to place <id> from neuro_places (the number after "p").
// neuro_go(p) or neuro_go(p, road | direct | explore)
exec function neuro_go( id : int, optional rs : name )
{
	var p : CNeuroProbe;

	p = NeuroProbe();
	if( rs != '' )
		p.nextStyle = p.StyleOf( rs ) + 1;
	p.GoPlace( id );
}

// Default route style: auto | road | direct | explore
exec function neuro_travel_style( rs : name )
{
	var p : CNeuroProbe;

	p = NeuroProbe();
	p.travelStyle = p.StyleOf( rs );
	p.Notify( "Travel style: " + p.StyleText( p.travelStyle ) );
}

// Walk to the nearest place on the map that hasn't been visited yet.
exec function neuro_explore()
{
	NeuroProbe().Explore();
}

// Plan to actor/container <id> with every planner mode and report, without walking.
exec function neuro_path_test( id : int )
{
	NeuroProbe().PathTest( id );
}

// Air, dive state and depth, for checking the air watch.
exec function neuro_air()
{
	var me : Vector;
	var wl : float;

	me = thePlayer.GetWorldPosition();
	wl = theGame.GetWorld().GetWaterLevel( me );
	NeuroProbe().Notify( "air " + FloatToStringPrec( thePlayer.GetStatPercents( BCS_Air ) * 100.0, 0 ) + "% (" + FloatToStringPrec( thePlayer.GetStat( BCS_Air ), 1 ) + "/" + FloatToStringPrec( thePlayer.GetStatMax( BCS_Air ), 1 ) + ")"
		+ " diving=" + NPBool( thePlayer.IsDiving() ) + " swimming=" + NPBool( thePlayer.IsSwimming() )
		+ " underSurface=" + FloatToStringPrec( wl - me.Z, 1 ) + "m water=" + FloatToStringPrec( theGame.GetWorld().GetWaterDepth( me, true ), 1 ) + "m"
		+ " invulnerable=" + NPBool( thePlayer.IsInvulnerable() ) );
}

// Containers more than 1.5 m under water within <range>, nearest first, with their IDs.
exec function neuro_underwater( optional range : float )
{
	var p : CNeuroProbe;
	var ents : array< CGameplayEntity >;
	var c : W3Container;
	var i : int;
	var r, depthV : float;
	var text : string;

	p = NeuroProbe();
	r = range;
	if( r <= 0 )
		r = 200.0;
	FindGameplayEntitiesInRange( ents, thePlayer, r, 300, '', 0, NULL, 'W3Container' );
	for( i = 0; i < ents.Size(); i += 1 )
	{
		c = (W3Container)ents[i];
		if( !c || c.IsEmpty() )
			continue;
		depthV = p.UnderwaterDepth( c.GetWorldPosition() );
		if( depthV > 1.5 )
			text += IntToString( p.IdOf( c ) ) + ": " + p.ContainerName( c ) + " " + FloatToStringPrec( VecDistance( thePlayer.GetWorldPosition(), c.GetWorldPosition() ), 0 ) + "m, " + FloatToStringPrec( depthV, 1 ) + "m deep<br>";
	}
	if( text == "" )
		text = "No containers more than 1.5 m under water within " + FloatToStringPrec( r, 0 ) + " m";
	p.Notify( text );
}

// Combat readout: Geralt's state and the enemies with IDs.
exec function neuro_combat()
{
	NeuroProbe().Notify( NeuroProbe().CombatStatus() );
}

// neuro_attack(id) light, neuro_attack(id, true) heavy; keeps attacking until it dies.
exec function neuro_attack( id : int, optional heavy : bool )
{
	NeuroProbe().Attack( id, heavy );
}

// neuro_dodge(left|right|back|forward), relative to the enemy. Default back.
exec function neuro_dodge( optional dir : name )
{
	if( NPDir( dir ) < 0 )
		NeuroProbe().Notify( "dodge: direction must be left, right, forward or back" );
	else
		NeuroProbe().Evade( NPDir( dir ), false );
}

exec function neuro_roll( optional dir : name )
{
	if( NPDir( dir ) < 0 )
		NeuroProbe().Notify( "roll: direction must be left, right, forward or back" );
	else
		NeuroProbe().Evade( NPDir( dir ), true );
}

function NPDir( dir : name ) : int
{
	if( dir == 'left' )		return 1;
	if( dir == 'right' )	return 2;
	if( dir == 'forward' || dir == 'toward' )	return 3;
	if( dir == '' || dir == 'back' || dir == 'backward' )	return 0;
	return -1;		// unknown: callers refuse
}

// neuro_draw / neuro_draw(steel) / neuro_draw(silver)
exec function neuro_draw( optional kind : name )
{
	if( kind == 'steel' )		NeuroProbe().Draw( 1 );
	else if( kind == 'silver' )	NeuroProbe().Draw( 2 );
	else if( kind == '' || kind == 'auto' )	NeuroProbe().Draw( 0 );
	else						NeuroProbe().Notify( "draw: steel, silver, or nothing for the right one for the enemy" );
}

exec function neuro_sheathe()
{
	NeuroProbe().Sheathe();
}

// neuro_sign_at(igni, id): cast at that enemy.
exec function neuro_sign_at( sign : name, id : int )
{
	var probe : CNeuroProbe;
	var target : CActor;

	probe = NeuroProbe();
	if( id >= 0 && id < probe.known.Size() )
		target = (CActor)probe.known[id];
	if( !target )
	{
		probe.Notify( "sign_at: unknown id " + IntToString( id ) + ", run neuro_combat first" );
		return;
	}
	if( sign == 'aard' )		probe.CastSign( ST_Aard, "Aard", target );
	else if( sign == 'quen' )	probe.CastSign( ST_Quen, "Quen", target );
	else if( sign == 'yrden' )	probe.CastSign( ST_Yrden, "Yrden", target );
	else if( sign == 'axii' )	probe.CastSign( ST_Axii, "Axii", target );
	else if( sign == 'igni' || sign == '' )	probe.CastSign( ST_Igni, "Igni", target );
	else						probe.Notify( "sign_at: signs are igni, aard, quen, yrden, axii" );
}

// Answer the "Enemies!" prompt: 1 fight, 2 run away, 3 ignore.
exec function neuro_threat( n : int )
{
	NeuroProbe().ChooseThreat( n );
}

// Bestiary tips for a monster, and the menu opened on its page. Empty: what beat Geralt last.
exec function neuro_bestiary( optional text : string )
{
	NeuroProbe().Bestiary( text );
}

// Close the bestiary / any common menu.
exec function neuro_close_menu()
{
	var root : CR4MenuBase;

	root = (CR4MenuBase)theGame.GetGuiManager().GetRootMenu();
	if( !root )
		NeuroProbe().Notify( "No menu is open" );
	else if( (CR4GwintGameMenu)root )
		NeuroProbe().Notify( "Gwent can't just be closed: leaving a match forfeits it (Q key)" );
	else if( root.GetMenuName() == 'DeathScreenMenu' )
		NeuroProbe().Notify( "On the death screen: neuro_continue() reloads the last checkpoint" );
	else
	{
		if( root.GetMenuName() == 'PopupMenu' )
			NeuroProbe().Notify( "Closed the window" );
		else if( root.GetMenuName() == 'NoticeBoardMenu' )
			NeuroProbe().Notify( "Stepped away from the notice board" );
		else
			NeuroProbe().Notify( "Closed the " + NameToString( root.GetMenuName() ) );
		root.CloseMenu();
	}
}

// One crossbow bolt at enemy <id>; knocks flying enemies down. Doesn't end an attack.
// neuro_bomb(id): throw a bomb at enemy id; neuro_bomb(id, samum) picks which bomb by name.
exec function neuro_bomb( id : int, optional bomb : name )
{
	var f : string;

	if( NeuroProbe().CiriCant( "Bombs" ) )
		return;
	f = StrLower( NameToString( bomb ) );
	if( f == "none" )
		f = "";
	NeuroProbe().ThrowBomb( id, f );
}

exec function neuro_shoot( id : int )
{
	if( NeuroProbe().CiriCant( "The crossbow" ) )
		return;
	NeuroProbe().Shoot( id );
}

// Run 20 m away from the enemies; ends any attack.
exec function neuro_retreat()
{
	NeuroProbe().Retreat();
}

// Run away from the nearest beehive while bee-swarm damage is active.
exec function neuro_escape_hazard()
{
	NeuroProbe().EscapeHazard();
}

// After a kill, go on to the next enemy (default on).
exec function neuro_auto_next( enable : bool )
{
	var probe : CNeuroProbe;

	probe = NeuroProbe();
	probe.autoNextOff = !enable;
	probe.Notify( "Next target after a kill: " + NPBool( enable ) );
}

// Potions in the quick slots, and drinking one (1-4), also mid-fight.
exec function neuro_potions()
{
	if( NeuroProbe().CiriCant( "Potions" ) )
		return;
	NeuroProbe().Notify( NeuroProbe().PotionsText() );
}

exec function neuro_drink( n : int )
{
	if( NeuroProbe().CiriCant( "Potions" ) )
		return;
	NeuroProbe().Drink( n );
}

// Slow-mo while a visible enemy winds up: neuro_combat_slowmo(0.15), 0 turns it off.
exec function neuro_combat_slowmo( scale : float )
{
	NeuroProbe().SetWindupSlowmo( scale );
}

// Walk up to person <id> (from neuro_nearby) and start talking.
exec function neuro_talk( id : int )
{
	NeuroProbe().TalkTo( id );
}

// Test helper: find the nearest person within 300 m whose name contains <text>, walk over, talk.
exec function neuro_talk_name( text : string )
{
	NeuroProbe().TalkByName( text );
}

// The dialogue options on screen, numbered for neuro_choose.
exec function neuro_choices()
{
	NeuroProbe().Notify( NeuroProbe().ChoicesText(), true );
}

// Dive straight down here (Geralt must be swimming); surfaces by itself when air runs low.
exec function neuro_dive()
{
	NeuroProbe().StartDive( 2 );
}

exec function neuro_surface()
{
	NeuroProbe().StartDive( 3 );
}

// Doors within 20 m and their state, in one log line.
exec function neuro_doors()
{
	var ents : array< CGameplayEntity >;
	var d : CDoorComponent;
	var i, n : int;
	var text : string;

	FindGameplayEntitiesInRange( ents, thePlayer, 20.0, 200 );
	for( i = 0; i < ents.Size(); i += 1 )
	{
		d = (CDoorComponent)ents[i].GetComponentByClassName( 'CDoorComponent' );
		if( d )
		{
			n += 1;
			text += " | " + FloatToStringPrec( VecDistance( thePlayer.GetWorldPosition(), ents[i].GetWorldPosition() ), 1 ) + "m open=" + NPBool( d.IsOpen() ) + " locked=" + NPBool( d.IsLocked() ) + " interactive=" + NPBool( d.IsInteractive() );
		}
	}
	NeuroProbe().NPLog( "doors", "entities=" + IntToString( ents.Size() ) + " doors=" + IntToString( n ) + text );
	NeuroProbe().Notify( IntToString( n ) + " door(s) within 20 m" + text );
}

// Close the loot window without taking anything more.
exec function neuro_close_loot()
{
	NeuroProbe().CloseLootWindow();
}

// Echo the last notifications into the log, so the debug port shows results that
// arrived after the command that started them (walks, loot).
exec function neuro_last()
{
	var i : int;
	var p : CNeuroProbe;
	var text, screen : string;

	// one line: rw3d -v only shows the first log line a command produces
	p = NeuroProbe();
	// one log line per message, newest first: rw3d truncates long lines and drops lines after
	// about a dozen, so the newest must come first
	for( i = p.recent.Size() - 1; i >= 0; i -= 1 )
		p.NPLog( "last", p.recent[i] );
	for( i = 0; i < p.recent.Size(); i += 1 )
		if( i >= p.recent.Size() - 8 )
			screen += "<br>" + p.recent[i];
	// also on screen (last 8): the log only reaches rw3d in some sessions
	theGame.GetGuiManager().ShowNotification( screen, 15000 );
}

// Walk to an actor by the ID from neuro_nearby.
exec function neuro_walk_to( id : int )
{
	NeuroProbe().WalkToId( id );
}

exec function neuro_stop()
{
	NeuroProbe().StopAll( true );
}

// Test 2: cast a sign toward the nearest hostile. neuro_sign(igni) / aard / quen / yrden / axii
exec function neuro_sign( optional sign : name )
{
	if( sign == 'aard' )		NeuroProbe().CastSign( ST_Aard, "aard" );
	else if( sign == 'quen' )	NeuroProbe().CastSign( ST_Quen, "quen" );
	else if( sign == 'yrden' )	NeuroProbe().CastSign( ST_Yrden, "yrden" );
	else if( sign == 'axii' )	NeuroProbe().CastSign( ST_Axii, "axii" );
	else if( sign == 'igni' || sign == '' )	NeuroProbe().CastSign( ST_Igni, "igni" );
	else						NeuroProbe().Notify( "sign: signs are igni, aard, quen, yrden, axii" );
}

// Test 3: hold guard from script. neuro_guard(true) / neuro_guard(false)
exec function neuro_guard( enable : bool )
{
	NeuroProbe().SetGuard( enable );
}

// Test 4: pick a dialogue option (0 = top one).
exec function neuro_choose( index : int )
{
	NeuroProbe().ChooseDialogue( index );
}

// Test 5: slow motion. neuro_slowmo(0.1) on, neuro_slowmo(1) off.
exec function neuro_slowmo( scale : float )
{
	NeuroProbe().SetSlowMo( scale );
}

// Test 5b: compare engine time with a real stopwatch (run once normal, once in slow-mo).
exec function neuro_clock()
{
	NeuroProbe().StartClockTest();
}

// For the bridge: notifications numbered after 'after', then the state line.
exec function neuro_poll( optional after : int, optional off : int )
{
	NeuroProbe().Poll( after, off );
}

// Ciri only. id from neuro_combat, -1 for the nearest enemy.
exec function neuro_blink( id : int )
{
	NeuroProbe().CiriSpecial( id, false );
}

exec function neuro_charge( id : int )
{
	NeuroProbe().CiriSpecial( id, true );
}

// ---------------------------------------------------------------- horse, supplies, crafting, objects
exec function neuro_call_horse()
{
	NeuroProbe().CallHorse();
}

exec function neuro_mount()
{
	NeuroProbe().MountHorse();
}

exec function neuro_dismount()
{
	NeuroProbe().DismountHorse();
}

// Riding: true = full speed (tires the horse), false = gallop.
exec function neuro_gallop( on : bool )
{
	var probe : CNeuroProbe;

	probe = NeuroProbe();		// a field can't be assigned through a call result
	probe.horseGallop = on;
	if( on )
		probe.Notify( "Riding at full speed" );
	else
		probe.Notify( "Riding at a gallop" );
}

exec function neuro_eat( id : int )
{
	if( NeuroProbe().CiriCant( "Eating" ) )
		return;
	NeuroProbe().Eat( id );
}

// neuro_oil(id) or neuro_oil(id, steel|silver)
exec function neuro_oil( id : int, optional sword : name )
{
	if( NeuroProbe().CiriCant( "Oils" ) )
		return;
	NeuroProbe().Oil( id, sword );
}

exec function neuro_rune( rune : int, item : int )
{
	if( NeuroProbe().CiriCant( "Runes" ) )
		return;
	NeuroProbe().Rune( rune, item );
}

exec function neuro_quickslot( id : int, slot : int )
{
	if( NeuroProbe().CiriCant( "Quick slots" ) )
		return;
	NeuroProbe().QuickSlot( id, slot );
}

exec function neuro_crafts()
{
	if( NeuroProbe().CiriCant( "Crafting" ) )
		return;
	NeuroProbe().Notify( NeuroProbe().CraftText() );
}

exec function neuro_craft( id : int )
{
	if( NeuroProbe().CiriCant( "Crafting" ) )
		return;
	NeuroProbe().Craft( id );
}

exec function neuro_sneak( on : bool )
{
	NeuroProbe().Sneak( on );
}

exec function neuro_objects( optional range : float )
{
	NeuroProbe().Notify( NeuroProbe().ObjectsText( range ) );
}

exec function neuro_use( id : int )
{
	NeuroProbe().Use( id );
}

exec function neuro_interact()
{
	NeuroProbe().Interact();
}



