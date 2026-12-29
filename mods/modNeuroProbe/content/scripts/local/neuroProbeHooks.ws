// =============================================================================
// Neuro Probe - hooks into vanilla classes via script annotations.
// Each wrapper calls the original (wrappedMethod) and only adds logging.
// Signatures are copied from the 5.02 vanilla scripts and must stay identical.
// =============================================================================

// ------------------------------------------------------------------ bootstrap

@addField(CR4Game)
var npProbeInstance : CNeuroProbe;

@addMethod(CR4Game)
public function GetNeuroProbe() : CNeuroProbe
{
	if( !this.npProbeInstance )
	{
		this.npProbeInstance = new CNeuroProbe in this;
		this.npProbeInstance.Init();
	}
	return this.npProbeInstance;
}

// Every frame: the menu watchdog (menus pause the game, so the player tick doesn't run).
@wrapMethod(CR4Game)
function OnTick()
{
	wrappedMethod();
	if( this.npProbeInstance )
		this.npProbeInstance.MenuTick();
}

@wrapMethod(CR4Player)
function OnSpawned( spawnData : SEntitySpawnData )
{
	var probe : CNeuroProbe;

	wrappedMethod( spawnData );
	probe = theGame.GetNeuroProbe();
	probe.NPLog( "player_spawned", "world=" + NPClean( theGame.GetWorld().GetDepotPath() ) );
	probe.OnPlayerSpawned();
}

// ------------------------------------------------------- attack wind-up timing
// Fires when an NPC's attack animation reaches its pre-attack window. We log
// start and end with the window length so we can measure reaction time.

@wrapMethod(CNewNPC)
function OnPreAttackEvent( animEventName : name, animEventType : EAnimationEventType, data : CPreAttackEventData, animInfo : SAnimationEventAnimInfo )
{
	wrappedMethod( animEventName, animEventType, data, animInfo );

	// A bare 'return;' in an event wrapper fails to compile on 5.02, so guard with if-blocks.
	if( this.GetTarget() == thePlayer )
		NPLogPreAttack( this, animEventName, animEventType, data, animInfo );
}

function NPLogPreAttack( npc : CNewNPC, animEventName : name, animEventType : EAnimationEventType, data : CPreAttackEventData, animInfo : SAnimationEventAnimInfo )
{
	var probe : CNeuroProbe;
	var phase : string;

	if( animEventType == AET_DurationStart )
		phase = "start";
	else if( animEventType == AET_DurationEnd )
		phase = "end";
	else
		phase = IntToString( (int)animEventType );

	probe = NeuroProbe();
	probe.NPLog( "pre_attack",
		"phase=" + phase +
		";attacker=" + NPClean( npc.GetDisplayName() ) +
		";attack=" + NameToString( data.attackName ) +
		";event=" + NameToString( animEventName ) +
		";anim=" + NameToString( GetAnimNameFromEventAnimInfo( animInfo ) ) +
		";windowLen=" + NPF( GetEventDurationFromEventAnimInfo( animInfo ) ) +
		";animTime=" + NPF( GetLocalAnimTimeFromEventAnimInfo( animInfo ) ) +
		";windowEndsAt=" + NPF( GetEventEndsAtTimeFromEventAnimInfo( animInfo ) ) +
		";parryable=" + NPBool( data.Can_Parry_Attack ) +
		";dodgeable=" + NPBool( data.canBeDodged ) +
		";swingType=" + IntToString( data.swingType ) +
		";swingDir=" + IntToString( data.swingDir ) +
		";range=" + NameToString( data.rangeName ) +
		";dist=" + NPF( VecDistance( thePlayer.GetWorldPosition(), npc.GetWorldPosition() ) ) +
		";angle=" + NPF( probe.AngleTo( npc ) ) +
		";guarded=" + NPBool( thePlayer.IsGuarded() ) +
		";timescale=" + NPF( theGame.GetTimeScale() ) );

	if( animEventType == AET_DurationStart )
		probe.OnWindUp( npc, data.Can_Parry_Attack, data.canBeDodged );
	else if( animEventType == AET_DurationEnd )
		probe.OnWindUpEnd( npc );
}

// ------------------------------------------------------------- hits on Geralt

// On CActor, which both Geralt's and Ciri's classes go through (Ciri's has no handler of its own).
@wrapMethod(CActor)
function OnTakeDamage( action : W3DamageAction )
{
	wrappedMethod( action );
	if( this == thePlayer )
		NPPlayerHit( action );
}

function NPPlayerHit( action : W3DamageAction )
{
	if( (W3Action_Attack)action || action.DealsAnyDamage() )
		NPLogHitTaken( action );
	if( !thePlayer.IsAlive() )
		NeuroProbe().OnGeraltDied( action.attacker );
}

function NPLogHitTaken( action : W3DamageAction )
{
	var attack		: W3Action_Attack;
	var attacker	: string;
	var attackName	: string;
	var parried, countered : bool;
	var probe : CNeuroProbe;
	var hitter : CActor;
	var maxHp : float;

	attack = (W3Action_Attack)action;
	attacker = "none";
	if( action.attacker )
		attacker = NPClean( action.attacker.GetDisplayName() );

	attackName = "";
	if( attack )
	{
		attackName = NameToString( attack.GetAttackName() );
		parried = attack.IsParried();
		countered = attack.IsCountered();
	}

	NeuroProbe().NPLog( "hit_taken",
		"attacker=" + attacker +
		";attack=" + attackName +
		";damage=" + NPF( action.GetDamageDealt() ) +
		";dodged=" + NPBool( action.WasDodged() ) +
		";parried=" + NPBool( parried ) +
		";countered=" + NPBool( countered ) +
		";guarded=" + NPBool( thePlayer.IsGuarded() ) +
		";hpAfter=" + NPF( thePlayer.GetStatPercents( BCS_Vitality ) ) );

	probe = NeuroProbe();
	// one per attacker every 2 s: fights would flood the 20-line feed otherwise
	if( action.DealsAnyDamage() && ( attacker != probe.lastHitBy || probe.Now() - probe.lastHitTime > 2.0 ) )
	{
		probe.lastHitBy = attacker;
		probe.lastHitTime = probe.Now();
		probe.Notify( "Geralt hit by " + attacker + ", HP " + probe.Pct( thePlayer.GetStatPercents( BCS_Vitality ) ) + probe.HitAdvice() );
	}
	// one blow worth 40 %+ of his health: that enemy is too strong to trade blows with
	hitter = (CActor)action.attacker;
	maxHp = thePlayer.GetStatMax( BCS_Vitality );
	if( hitter && maxHp > 0 && action.GetDamageDealt() >= 0.4 * maxHp )
		probe.HardHit( hitter, action.GetDamageDealt() / maxHp );
}

// ------------------------------------------------------------------ dialogue

@wrapMethod(CR4HudModuleDialog)
function OnDialogChoicesSet( choices : array< SSceneChoice >, alternativeUI : bool )
{
	var i : int;
	var probe : CNeuroProbe;
	var line : string;

	wrappedMethod( choices, alternativeUI );

	probe = NeuroProbe();
	probe.lastChoiceCount = choices.Size();
	probe.timerWarned = false;
	probe.choiceTexts.Clear();
	probe.NPLog( "dialog_choices", "count=" + IntToString( choices.Size() ) );

	for( i = 0; i < choices.Size(); i += 1 )
	{
		// what Neuro reads: number, text, and what kind of option it is
		line = IntToString( i ) + ": " + NPClean( choices[i].description ) + probe.ChoiceIcon( choices[i].dialogAction );
		if( choices[i].emphasised )
			line += " [Important]";
		if( choices[i].previouslyChoosen )
			line += " [Asked before]";
		if( choices[i].disabled )
			line += " [Unavailable]";
		probe.choiceTexts.PushBack( line );
		probe.NPLog( "dialog_choice",
			"index=" + IntToString( i ) +
			";text=" + NPClean( choices[i].description ) +
			";disabled=" + NPBool( choices[i].disabled ) +
			";emphasised=" + NPBool( choices[i].emphasised ) +
			";seenBefore=" + NPBool( choices[i].previouslyChoosen ) +
			";icon=" + IntToString( (int)choices[i].dialogAction ) );
	}
	probe.Notify( probe.ChoicesText(), true );
}

@wrapMethod(CR4HudModuleDialog)
function OnDialogOptionAccepted( index : int )
{
	var probe : CNeuroProbe;

	// Fields can't be assigned through a call result (NeuroProbe().x = ...) on 5.02.
	probe = NeuroProbe();
	probe.NPLog( "dialog_accepted", "index=" + IntToString( index ) );
	if( index >= 0 && index < probe.choiceTexts.Size() )
		probe.Notify( "Chose " + probe.choiceTexts[index], true );
	probe.lastChoiceCount = 0;
	probe.choiceTexts.Clear();
	wrappedMethod( index );
}

@wrapMethod(CR4HudModuleDialog)
function OnDialogSentenceSet( text : string, optional alternativeUI : bool )
{
	wrappedMethod( text, alternativeUI );
	NeuroProbe().NPLog( "dialog_sentence", "text=" + NPClean( text ) );
	NeuroProbe().Speech( "", text, true );		// conversation lines come without a speaker name
}

@wrapMethod(CR4HudModuleDialog)
function OnDialogChoiceTimeoutSet( timeOutPercent : float )
{
	var probe : CNeuroProbe;

	wrappedMethod( timeOutPercent );
	probe = NeuroProbe();
	probe.NPLog( "dialog_timer", "percent=" + NPF( timeOutPercent ) );
	// timed choices pick for you when time runs out: say so once per choice
	if( !probe.timerWarned && timeOutPercent > 0 )
	{
		probe.timerWarned = true;
		probe.Notify( "Timed choice: answer quickly! " + probe.ChoicesText(), true );
	}
}

// ----------------------------------------------------------------- subtitles
// Lines outside conversations (quest chatter, ambient), with the speaker's name: sent to Neuro as text
// (Speech), the way the Skyrim integration does; neuro_speech(false) turns that off.

@wrapMethod(CR4HudModuleSubtitles)
function OnSubtitleAdded( id : int, speakerNameDisplayText : string, htmlString : string, alternativeUI : bool )
{
	wrappedMethod( id, speakerNameDisplayText, htmlString, alternativeUI );
	NeuroProbe().NPLog( "subtitle_added", "id=" + IntToString( id ) + ";speaker=" + NPClean( speakerNameDisplayText ) + ";text=" + NPClean( htmlString ) );
	NeuroProbe().Speech( speakerNameDisplayText, htmlString, theGame.IsDialogOrCutscenePlaying() );
}

@wrapMethod(CR4HudModuleSubtitles)
function OnSubtitleRemoved( id : int )
{
	wrappedMethod( id );
	NeuroProbe().NPLog( "subtitle_removed", "id=" + IntToString( id ) );
}

// -------------------------------------------------------------------- quests

@wrapMethod(CR4HudModuleJournalUpdate)
function AddQuestUpdate( journalQuest : CJournalQuest, isQuestUpdate : bool ) : void
{
	var objective : CJournalQuestObjective;
	var objectiveText : string;
	var isNew : bool;

	isNew = thePlayer.NPQuestUnseen( journalQuest.guid );		// before the HUD marks it seen
	wrappedMethod( journalQuest, isQuestUpdate );

	objectiveText = "";
	objective = theGame.GetJournalManager().GetHighlightedObjective();
	if( objective )
		objectiveText = NPClean( GetLocStringById( objective.GetTitleStringId() ) );

	NeuroProbe().NPLog( "quest_update",
		"quest=" + NPClean( GetLocStringById( journalQuest.GetTitleStringId() ) ) +
		";status=" + IntToString( (int)theGame.GetJournalManager().GetEntryStatus( journalQuest ) ) +
		";isUpdate=" + NPBool( isQuestUpdate ) +
		";trackedObjective=" + objectiveText );
	NeuroProbe().SaveHint( "Quest updated" );
	NeuroProbe().QuestNotice( journalQuest, isNew );
}

@wrapMethod(CR4HudModuleJournalUpdate)
function AddAlchemySchematicUpdate( schematicName : name ) : void
{
	wrappedMethod( schematicName );
	NeuroProbe().Notify( "New alchemy formula: " + NPClean( GetLocStringByKeyExt( theGame.GetDefinitionsManager().GetItemLocalisationKeyName( schematicName ) ) ) + ". neuro_alchemy() shows whether Geralt can brew it" );
}

@wrapMethod(CR4HudModuleJournalUpdate)
function AddCraftingSchematicUpdate( schematicName : name ) : void
{
	wrappedMethod( schematicName );
	NeuroProbe().Notify( "New crafting diagram: " + NPClean( GetLocStringByKeyExt( theGame.GetDefinitionsManager().GetItemLocalisationKeyName( schematicName ) ) ) + " (blacksmiths and armorers craft from diagrams)" );
}

@wrapMethod(CR4HudModuleJournalUpdate)
function AddItemRecivedDuringSceneUpdate( itemName : name, optional quantity : int ) : void
{
	wrappedMethod( itemName, quantity );
	NeuroProbe().OnSceneItem( itemName, quantity );
}

// IsNewQuest without its side effect: it marks the quest as seen, and the HUD's own call has to stay the
// first one (or the HUD shows "Quest updated" for a new quest).
@addMethod(CR4Player)
public function NPQuestUnseen( guid : CGUID ) : bool
{
	var i : int;

	for( i = 0; i < displayedQuestsGUID.Size(); i += 1 )
		if( displayedQuestsGUID[i] == guid )
			return false;
	return true;
}

// ---------------------------------------------------------------- loot window
// Lets the probe read the open loot window's own list, so Neuro's item numbers match
// what chat sees on screen.

@addMethod(CR4LootPopup)
public function NeuroCount() : int
{
	return m_cachedItems.Size();
}

@addMethod(CR4LootPopup)
public function NeuroLabel( i : int ) : string
{
	var data : CLootPopupItemData;

	data = m_cachedItems[i];
	return NPClean( data.m_label );
}

@addMethod(CR4LootPopup)
public function NeuroItems() : string
{
	var data : CLootPopupItemData;
	var i, j, qty : int;
	var text : string;

	for( i = 0; i < m_cachedItems.Size(); i += 1 )
	{
		data = m_cachedItems[i];
		qty = 0;
		for( j = 0; j < data.m_owningContainers.Size(); j += 1 )
			qty += data.m_owningContainers[j].m_quantity;
		text += IntToString( i ) + ": " + NPClean( data.m_label );
		if( qty > 1 )
			text += " x" + IntToString( qty );
		text += "<br>";
	}
	return text;
}

// ---------------------------------------------------------------- steering (virtual stick)
// Overriding move direction/speed at the end of UpdateLocomotion didn't move Geralt: the
// animation graph and input readiness are all derived from the stick earlier in the frame.
// So while the probe steers, every place that reads the left stick gets a fake stick instead,
// and the game's normal locomotion (animation, collisions, slopes, doors that swing) does the
// rest, exactly as for a real controller. Real stick/keyboard input cancels the walk.

function NeuroSteering() : bool
{
	return theGame.GetNeuroProbe().steerActive;
}

// Camera-relative stick vector for the probe's world heading; length = speed (1 run, 0.6 walk).
function NeuroStickVector() : Vector
{
	var probe : CNeuroProbe;
	var camDir : Vector;
	var speed : float;

	probe = theGame.GetNeuroProbe();
	camDir = theCamera.GetCameraDirection();
	camDir.Z = 0;
	speed = probe.steerSpeed;
	if( probe.sneakOn && speed > 0.45 )
		speed = 0.45;
	return VecFromHeading( probe.steerHeading - VecHeading( camDir ) ) * speed;
}

@wrapMethod(CR4LocomotionPlayerControllerScript)
function UpdateLocomotion()
{
	var probe : CNeuroProbe;
	var real : Vector;

	probe = theGame.GetNeuroProbe();
	if( probe.steerActive )
	{
		// the native input still reports the real stick: the player is taking over
		real.X = theInput.GetActionValue( 'GI_AxisLeftX' );
		real.Y = theInput.GetActionValue( 'GI_AxisLeftY' );
		if( VecLength2D( real ) > 0.2 )
		{
			probe.steerActive = false;
			probe.steerCancelled = true;
		}
		// Where the game forbids sprinting (interiors, palaces) this switch means "run", and without it even
		// a full stick only walks (1.7 m/s against 5). At a push of 0.8 or less it walks either way.
		else if( !thePlayer.IsActionAllowed( EIAB_Sprint ) )
			thePlayer.SetSprintToggle( probe.steerSpeed > 0.8 );
	}
	probe.CombatTick();
	probe.CameraTick();
	wrappedMethod();
}

// The exploration camera holds its heading while rawPlayerSpeed is 0 (exploration.ws
// OnGameCameraPostTick), and the game's auto-centre goes by it too; HandleMovement sets it from the
// real stick only, so during a walk the camera froze on one heading (measured 2026-12-02). While the
// probe steers, report its stick here as well: the camera then follows the walk like a real player's.
@wrapMethod(CPlayer)
function HandleMovement( deltaTime : float )
{
	var probe : CNeuroProbe;

	wrappedMethod( deltaTime );
	probe = theGame.GetNeuroProbe();
	if( !probe.steerActive || probe.steerSpeed <= 0 )
		return;
	rawPlayerSpeed = 0.9 * MinF( probe.steerSpeed, 1.0 );
	rawPlayerHeading = probe.steerHeading;
	bLAxisReleased = false;
}

// Climbing, vaulting and jumps read the raw stick in the exploration input, not the
// locomotion hooks below: give them Neuro's stick too (same maths as the vanilla
// UpdateDirectionVectors / UpdateHeading, which are private, so this wraps the public Update).
@wrapMethod(CExplorationInput)
function Update( _Dt : float )
{
	var cam : Vector;

	wrappedMethod( _Dt );
	if( !NeuroSteering() )
		return;
	m_InputMoveOnPadV = NeuroStickVector();
	m_InputMoveOnPadV.Z = 0.0f;
	m_InputMoveOnPadV.W = 0.0f;
	m_InputModuleF = VecLength2D( m_InputMoveOnPadV );
	if( m_InputModuleF < 0.1f )
		return;
	if( m_InputModuleF > 1.0f )
		m_InputModuleF = 1.0f;
	m_InputMoveOnPadNormalizedV = VecNormalize2D( m_InputMoveOnPadV );
	cam = theCamera.GetCameraRight() * m_InputMoveOnPadV.X + theCamera.GetCameraForward() * m_InputMoveOnPadV.Y;
	m_InputMoveOnCameraNormalizedV = VecNormalize( cam );
	m_InputMoveOnPlaneV = cam;
	m_InputMoveOnPlaneV.Z = 0.0f;
	m_InputMoveOnPlaneNormalizedV = VecNormalize( m_InputMoveOnPlaneV );
	m_InputMoveOnPlaneV = m_InputModuleF * m_InputMoveOnPlaneNormalizedV;
	m_InputMoveHeadingOnPlaneF = AngleNormalize180( VecHeading( m_InputMoveOnPlaneV ) );
	m_InputMoveDiffOnHeadingF = AngleDistance( m_InputMoveHeadingOnPlaneF, AngleNormalize180( thePlayer.GetHeading() ) );
}

// Without the jump key the game only climbs with the remaster's auto-climb setting on. While a
// walk pushes at a ledge on purpose (probe.climbOK), Neuro's stick counts as the climb input.
// The rest of the climb checks (StateWantsToEnter: is there a ledge, which climb) still run.
@wrapMethod(CExplorationStateClimb)
function StateCanEnter( curStateName : name ) : bool
{
	var ok : bool;

	ok = wrappedMethod( curStateName );
	if( ok || !theGame.GetNeuroProbe().climbOK || !NeuroSteering() || thePlayer.IsInCombat() )
		return ok;
	return thePlayer.IsActionAllowed( EIAB_Climb ) && thePlayer.IsActionAllowed( EIAB_Movement ) && thePlayer.IsActionAllowed( EIAB_Jump );
}

// At a ladder the mod walked him to (probe.ladderOK, NPTakeLadder), the interact input counts as
// pressed: the game mounts the ladder exactly as on E, with no key press from outside. Off again once
// he's on it (there the key means letting go).
@wrapMethod(CExplorationInput)
function IsInteractionJustPressed() : bool
{
	var b : bool;

	b = wrappedMethod();
	if( !b && theGame.GetNeuroProbe().ladderOK && NeuroSteering() )
		return true;
	return b;
}

// ---------------------------------------------------------------- riding
// While Neuro travels mounted, the walk's steering drives Roach: these setters feed the horse's
// behaviour graph every frame, so swapping their values steers it like the stick would.

function NeuroRiding( comp : W3HorseComponent ) : bool
{
	var probe : CNeuroProbe;

	probe = theGame.GetNeuroProbe();
	return probe && probe.steerActive && thePlayer.IsUsingHorse() && comp == thePlayer.GetUsedHorseComponent();
}

// -1..1, positive turns right (headings grow to the left)
function NeuroHorseTurn( comp : W3HorseComponent ) : float
{
	var ent : CEntity;

	ent = comp.GetEntity();
	return ClampF( AngleDistance( ent.GetHeading(), theGame.GetNeuroProbe().steerHeading ) / 180.0, -1.0, 1.0 );
}

@wrapMethod(W3HorseComponent)
function InternalSetDirection( value : float )
{
	if( NeuroRiding( this ) )
		value = NeuroHorseTurn( this );
	wrappedMethod( value );
}

@wrapMethod(W3HorseComponent)
function InternalSetRotation( value : float )
{
	if( NeuroRiding( this ) )
		value = ClampF( NeuroHorseTurn( this ) * 2.0, -1.0, 1.0 );
	wrappedMethod( value );
}

// speeds as the horse state names them: 2 trot, 3 gallop, 4 the fastest
@wrapMethod(W3HorseComponent)
function InternalSetSpeed( value : float )
{
	var probe : CNeuroProbe;

	if( NeuroRiding( this ) )
	{
		probe = theGame.GetNeuroProbe();
		value = 3.0;
		if( probe.horseGallop )
			value = 4.0;
		if( probe.steerSpeed < 0.7 )
			value = 2.0;		// close to the goal: trot
	}
	wrappedMethod( value );
}

// Attacks, signs and dodges take their direction from here (camera heading on PC). While the
// probe sets headingOverride, they go toward the enemy / direction Neuro picked instead.
@wrapMethod(CR4Player)
function ProcessCombatActionHeading( action : EBufferActionType ) : float
{
	var h : float;
	var probe : CNeuroProbe;

	h = wrappedMethod( action );
	probe = theGame.GetNeuroProbe();
	if( probe.headingOverride )
		h = probe.overrideHeading;
	return h;
}

@wrapMethod(CR4LocomotionPlayerControllerScript)
function CalculateInputVector() : Vector
{
	var v : Vector;

	if( NeuroSteering() )
	{
		v = NeuroStickVector();
		return v;
	}
	v = wrappedMethod();
	return v;
}

@wrapMethod(CR4LocomotionPlayerControllerScript)
function CalculateInputAngularSpeed() : float
{
	var f : float;

	if( NeuroSteering() )
		return 0.0;
	f = wrappedMethod();
	return f;
}

@wrapMethod(CR4LocomotionPlayerControllerScript)
function GetInputHeading() : float
{
	var f : float;

	if( NeuroSteering() )
	{
		f = AngleNormalize( VecHeading( NeuroStickVector() ) );
		return f;
	}
	f = wrappedMethod();
	return f;
}

@wrapMethod(CR4LocomotionPlayerControllerScript)
function GetInputInPlayerSpace( playerHeadingInCamSpace : float, out anyInput : bool ) : Vector
{
	var v : Vector;
	var inputHeading : float;

	if( NeuroSteering() )
	{
		// same maths as vanilla, with the fake stick
		anyInput = true;
		inputHeading = AngleNormalize( VecHeading( NeuroStickVector() ) );
		v = VecFromHeading( -( playerHeadingInCamSpace - inputHeading ) + player.GetHeading() );
		return v;
	}
	v = wrappedMethod( playerHeadingInCamSpace, anyInput );
	return v;
}

@wrapMethod(CR4Player)
function WouldLikeToMove() : bool
{
	var b : bool;

	if( NeuroSteering() )
		return true;
	b = wrappedMethod();
	return b;
}

// ---------------------------------------------------------------- diving
// The swimming state sets 'divePitch' from the DiveUp/DiveDown buttons every frame in its
// camera post-tick (private, and methods inside states can't be wrapped). Right after that
// it calls parent.IsCameraLockedToTarget(), a plain CPlayer function, so the probe's dive
// pitch is applied there: same frame, after the game's own write. Only while a dive runs.

@wrapMethod(CPlayer)
function IsCameraLockedToTarget() : bool
{
	var b : bool;
	var probe : CNeuroProbe;

	probe = theGame.GetNeuroProbe();
	if( probe.diveActive && thePlayer.IsDiving() )
	{
		SetBehaviorVariable( 'divePitch', probe.divePitchCmd );
		// camera pitch also steers a dive (negative = down), as with mouse look
		SetBehaviorVariable( 'cameraPitch', 40.0 * probe.divePitchCmd );
	}
	b = wrappedMethod();
	return b;
}
