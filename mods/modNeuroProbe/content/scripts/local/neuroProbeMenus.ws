// =============================================================================
// Neuro Probe - menus: inventory (equip / drop / sell), skills, alchemy.
// The probe does the work through the game's own functions; these hooks only let it
// read the open menus and refresh them so chat sees the change.
// =============================================================================

@addMethod(CR4InventoryMenu)
public function NeuroIsShop() : bool
{
	if( _shopNpc )
		return true;
	return false;
}

// What the open shop pays for one of this item (0 = won't buy it).
@addMethod(CR4InventoryMenu)
public function NeuroSellPrice( item : SItemUniqueId ) : int
{
	var invItem : SInventoryItem;
	var comp : CInventoryComponent;

	if( !_shopNpc || !_shopInv )
		return 0;
	invItem = _playerInv.GetInventoryComponent().GetItem( item );
	comp = _shopInv.GetInventoryComponent();
	return comp.GetInventoryItemPriceModified( invItem, true );
}

@addMethod(CR4InventoryMenu)
public function NeuroShopMoney() : int
{
	var comp : CInventoryComponent;

	if( !_shopInv )
		return 0;
	comp = _shopInv.GetInventoryComponent();
	return comp.GetMoney();
}

// The open shop's own inventory (NULL when no shop is open).
@addMethod(CR4InventoryMenu)
public function NeuroShopInv() : CInventoryComponent
{
	if( !_shopNpc || !_shopInv )
		return NULL;
	return _shopInv.GetInventoryComponent();
}

// What the shop shows for sale ('NoShow' items stay hidden, as on screen).
@addMethod(CR4InventoryMenu)
public function NeuroShopItems() : array< SItemUniqueId >
{
	var items, res : array< SItemUniqueId >;
	var comp : CInventoryComponent;
	var i : int;

	if( !_shopNpc || !_shopInv )
		return res;
	comp = _shopInv.GetInventoryComponent();
	comp.GetAllItems( items );
	for( i = 0; i < items.Size(); i += 1 )
	{
		if( !comp.ItemHasTag( items[i], 'NoShow' ) )
			res.PushBack( items[i] );
	}
	return res;
}

@addMethod(CR4InventoryMenu)
public function NeuroIsStash() : bool
{
	return _currentState == IMS_Stash;
}

// Select a recipe on the open menu (list highlight follows the details pane).
@addMethod(CR4AlchemyMenu)
public function NeuroSelect( tag : name )
{
	currentTag = tag;
	OnEntrySelected( tag );
}



@addMethod(CR4AlchemyMenu)
public function NeuroCurrentTag() : name
{
	return currentTag;
}

@addMethod(CR4AlchemyMenu)
public function NeuroRefresh()
{
	PopulateData();
	UpdateItemsCounter();
}

// ------------------------------------------------------------------ commands

// neuro_inventory / neuro_inventory(alchemy|ingredients|junk|all); default: gear
exec function neuro_inventory( optional filter : name )
{
	var f : string;

	if( NeuroProbe().CiriCant( "The inventory" ) )
		return;
	f = NameToString( filter );
	if( f == "" || f == "None" )
		f = "gear";
	NeuroProbe().Notify( NeuroProbe().InventoryText( f ) );
}

exec function neuro_equip( id : int )
{
	if( NeuroProbe().CiriCant( "Equipping" ) )
		return;
	NeuroProbe().Equip( id );
}

// Refuses equipped, best-of-kind, set, quest, alchemy items and repair kits.
exec function neuro_drop( id : int, optional qty : int )
{
	if( NeuroProbe().CiriCant( "Dropping items" ) )
		return;
	NeuroProbe().Drop( id, qty );
}

// Only with a merchant's shop open; same protection as drop.
exec function neuro_sell( id : int, optional qty : int )
{
	if( NeuroProbe().CiriCant( "Selling" ) )
		return;
	NeuroProbe().Sell( id, qty );
}

// neuro_show(inventory|skills|alchemy|bestiary|map): open that page for chat.
exec function neuro_show( optional what : name )
{
	NeuroProbe().ShowMenu( what );
}

// Skills, mutagens and alchemy open the game's own menus too, so chat sees them.
exec function neuro_skills()
{
	if( NeuroProbe().CiriCant( "Skills" ) )
		return;
	NeuroProbe().ShowPanel( 'skills' );
	NeuroProbe().Notify( NeuroProbe().SkillsText() );
}

exec function neuro_skill_info( id : int )
{
	if( NeuroProbe().CiriCant( "Skills" ) )
		return;
	NeuroProbe().ShowSkill( (ESkill)id );
	NeuroProbe().SkillInfo( id );
}

// neuro_learn(id) or neuro_learn(id, slot) to also put it in that slot.
exec function neuro_learn( id : int, optional slot : int )
{
	if( NeuroProbe().CiriCant( "Skills" ) )
		return;
	NeuroProbe().ShowSkill( (ESkill)id );
	NeuroProbe().Learn( id, slot );
}

exec function neuro_slot_skill( id : int, slot : int )
{
	if( NeuroProbe().CiriCant( "Skills" ) )
		return;
	NeuroProbe().ShowSkill( (ESkill)id );
	NeuroProbe().SlotSkill( id, slot );
}

// neuro_alchemy() what she can brew now; neuro_alchemy(all) every known recipe
exec function neuro_alchemy( optional which : name )
{
	if( NeuroProbe().CiriCant( "Alchemy" ) )
		return;
	NeuroProbe().ShowPanel( 'alchemy' );
	NeuroProbe().Notify( NeuroProbe().AlchemyText( which == 'all' ) );
}

exec function neuro_brew( id : int )
{
	if( NeuroProbe().CiriCant( "Alchemy" ) )
		return;
	NeuroProbe().ShowRecipe( id );
	NeuroProbe().Brew( id );
}

// The skill tree finished opening: show the tab of the skill Neuro is working on.
@wrapMethod(CR4CharacterDupeMenu)
function OnConfigUI()
{
	wrappedMethod();
	NeuroProbe().OnSkillMenuOpened( this );
}

// ------------------------------------------------------------------ Skyrim lessons

// A merchant's shop just opened: tell Neuro, with a stock-up nudge if she's short of essentials.
@wrapMethod(CR4InventoryMenu)
function OnConfigUI()
{
	wrappedMethod();
	if( NeuroIsShop() )
		NeuroProbe().OnShopOpened();
}

// Use a fitting repair kit on item id (from neuro_inventory).
exec function neuro_repair( id : int )
{
	if( NeuroProbe().CiriCant( "Repairs" ) )
		return;
	NeuroProbe().Repair( id );
}

// What the open shop sells: neuro_shop() / neuro_shop(sword) filters by name or category.
exec function neuro_shop( optional filter : string )
{
	if( NeuroProbe().CiriCant( "Shops" ) )
		return;
	NeuroProbe().Notify( NeuroProbe().ShopText( filter ) );
}

// Buy s<n> from the last neuro_shop list (qty defaults to 1).
exec function neuro_buy( id : int, optional qty : int )
{
	if( NeuroProbe().CiriCant( "Shops" ) )
		return;
	NeuroProbe().Buy( id, qty );
}

exec function neuro_sell_junk()
{
	if( NeuroProbe().CiriCant( "Shops" ) )
		return;
	NeuroProbe().SellJunk();
}

exec function neuro_stash_open()
{
	if( NeuroProbe().CiriCant( "The stash" ) )
		return;
	NeuroProbe().OpenStash();
}

exec function neuro_stash( id : int, optional qty : int )
{
	if( NeuroProbe().CiriCant( "The stash" ) )
		return;
	NeuroProbe().Stash( id, qty );
}

exec function neuro_unstash( id : int, optional qty : int )
{
	if( NeuroProbe().CiriCant( "The stash" ) )
		return;
	NeuroProbe().Unstash( id, qty );
}

exec function neuro_quests()
{
	NeuroProbe().Notify( NeuroProbe().QuestsText() );
}

exec function neuro_track( id : int )
{
	NeuroProbe().TrackQuest( id );
}

// neuro_follow_quest() or neuro_follow_quest(road | direct | explore)
exec function neuro_follow_quest( optional rs : name )
{
	var p : CNeuroProbe;

	p = NeuroProbe();
	if( rs != '' )
		p.nextStyle = p.StyleOf( rs ) + 1;
	p.FollowQuest();
}

exec function neuro_unstuck()
{
	NeuroProbe().Unstuck();
}

// neuro_meditate() until morning, or neuro_meditate(hours)
exec function neuro_meditate( optional hours : int )
{
	if( NeuroProbe().CiriCant( "Meditation" ) )
		return;
	NeuroProbe().MeditateHours( hours );
}

// seconds before an idle menu is closed; 0 = off
exec function neuro_menu_watchdog( secs : float )
{
	var probe : CNeuroProbe;

	probe = NeuroProbe();
	probe.menuWatchOff = secs <= 0;
	probe.menuWatchSecs = secs;
	probe.Notify( "Menu watchdog: " + FloatToStringPrec( secs, 0 ) + " s" );
}

// Check the keep-rules: every equipped, quest, repair and unique top item must be protected.
exec function neuro_selftest()
{
	NeuroProbe().SelfTest();
}

// ------------------------------------------------------------------ haggling / bet popups

@addMethod(CR4HudModuleDialog)
public function NeuroIsBet() : bool
{
	return isBet;
}

@addMethod(CR4HudModuleDialog)
public function NeuroIsReverse() : bool
{
	return isReverseHaggling;
}

@addMethod(CR4HudModuleDialog)
public function NeuroLastResult() : ENegotiationResult
{
	return m_LastNegotiationResult;
}

// What the slider is for, in words Neuro can act on.
@addMethod(CR4HudModuleDialog)
public function NeuroSliderText() : string
{
	var rewrd : SReward;

	if( isBet )
	{
		theGame.GetReward( currentRewardName, rewrd );
		return "Bet: how much? 1 to " + IntToString( rewrd.gold ) + " crowns (Geralt has " + IntToString( thePlayer.GetMoney() ) + "). neuro_haggle(amount)";
	}
	if( isReverseHaggling )
		return "Haggle the price down: they ask " + IntToString( maxHaggleValue ) + ", the lowest possible is " + IntToString( minimalHagglingReward ) + ". Push too low and they get angry (anger " + FloatToStringPrec( anger, 0 ) + "/100; at 100 it's over). neuro_haggle(amount), or neuro_haggle_safe() to pay the asking price";
	return "Haggle the reward: they offer " + IntToString( minimalHagglingReward ) + ", at most " + IntToString( maxHaggleValue ) + ". Ask too much and they get angry (anger " + FloatToStringPrec( anger, 0 ) + "/100; at 100 Geralt gets the base pay). neuro_haggle(amount), or neuro_haggle_safe() to take the offer";
}

@wrapMethod(CR4HudModuleDialog)
function OpenMonsterHuntNegotiationPopup( rewardName : name, minimalGold : int, alwaysSuccessful : bool, optional isItemReward : bool )
{
	wrappedMethod( rewardName, minimalGold, alwaysSuccessful, isItemReward );
	NeuroProbe().Notify( this.NeuroSliderText() );
}

@wrapMethod(CR4HudModuleDialog)
function OpenLowerPriceNegotiationPopup( controlFact : string, bestBarginModifier : float, optional lowestPriceModifier : float )
{
	wrappedMethod( controlFact, bestBarginModifier, lowestPriceModifier );
	NeuroProbe().Notify( this.NeuroSliderText() );
}

@wrapMethod(CR4HudModuleDialog)
function OpenBetPopup( rewardName : name, overrideCurrent : int )
{
	wrappedMethod( rewardName, overrideCurrent );
	if( this.NeuroIsBet() )
		NeuroProbe().Notify( this.NeuroSliderText() );
}

// neuro_haggle() describes the open popup; neuro_haggle(amount) answers it.
exec function neuro_haggle( optional amount : int )
{
	var probe : CNeuroProbe;
	var data : DialogueSliderData;

	probe = NeuroProbe();
	data = probe.SliderPopup();
	if( amount <= 0 && data && data.dialogueRef )
		probe.Notify( data.dialogueRef.NeuroSliderText() );
	else
		probe.Haggle( amount, false );
}

// The answer that can't go wrong: take the offer / pay the asking price / bet the minimum.
exec function neuro_haggle_safe()
{
	NeuroProbe().Haggle( 0, true );
}

// The menu watchdog's clock while a menu pauses the game (no script ticks then): the Neuro
// bridge calls this every few seconds. Closes idle menus, answers an idle haggling popup.
exec function neuro_menu_tick()
{
	NeuroProbe().MenuTick();
}

// Press "Continue" on the tutorial on screen (Neuro got its text when it appeared).
exec function neuro_tutorial_continue()
{
	NeuroProbe().ContinueTutorial();
}

// ------------------------------------------------------------------ tutorial popups

@addMethod(CR4TutorialPopup)
public function NeuroText() : string
{
	if( !m_DataObject )
		return "";
	return m_DataObject.messageTitle + ": " + m_DataObject.messageText;
}

// The same as pressing Continue (fullscreen ones have no user close, so request it directly).
@addMethod(CR4TutorialPopup)
public function NeuroContinue()
{
	if( m_DataObject && m_DataObject.fullscreen )
		RequestClose( true );
	else
		OnCloseByUser();
}

@wrapMethod(CR4TutorialPopup)
function CreateTutorialHint( optional showAnimation : bool )
{
	wrappedMethod( showAnimation );
	NeuroProbe().OnTutorialShown( this.NeuroText() );
}

// ------------------------------------------------------------------ map, waypoints, fast travel

// What the map shows around Geralt: quest objective, places, waypoints. Opens the map for chat.
exec function neuro_map( optional range : float )
{
	var r : float;

	r = range;
	if( r <= 0 )
		r = 600.0;
	NeuroProbe().Notify( NeuroProbe().MapText( r ) );
	NeuroProbe().ShowMenu( 'map' );
}

// Waypoint on place p<n> from neuro_map / neuro_places.
exec function neuro_waypoint( id : int )
{
	NeuroProbe().WaypointAtPlace( id );
}

// Waypoint <metres> away: neuro_waypoint_dir(200, northeast)
exec function neuro_waypoint_dir( metres : float, dir : name )
{
	NeuroProbe().WaypointToward( metres, dir );
}

exec function neuro_waypoints()
{
	NeuroProbe().Notify( NeuroProbe().WaypointsText() );
}

exec function neuro_remove_waypoint( id : int )
{
	NeuroProbe().RemoveWaypoint( id );
}

exec function neuro_go_waypoint( id : int, optional rs : name )
{
	var p : CNeuroProbe;

	p = NeuroProbe();
	if( rs != '' )
		p.nextStyle = p.StyleOf( rs ) + 1;
	p.GoWaypoint( id );
}

exec function neuro_signposts()
{
	NeuroProbe().Notify( NeuroProbe().SignpostsText() );
}

exec function neuro_fast_travel( id : int )
{
	NeuroProbe().FastTravel( id );
}

// ------------------------------------------------------------------ mutagens

// Mutagen slots, their linked skills and bonus, and the spare mutagens with where they fit best.
exec function neuro_mutagens()
{
	if( NeuroProbe().CiriCant( "Mutagens" ) )
		return;
	NeuroProbe().ShowPanel( 'skills' );		// mutagen slots sit around the skill slots
	NeuroProbe().Notify( NeuroProbe().MutagensText() );
}

// neuro_slot_mutagen(id, slot): id from neuro_mutagens / neuro_inventory, slot M1..M4 as 1..4
exec function neuro_slot_mutagen( id : int, slot : int )
{
	if( NeuroProbe().CiriCant( "Mutagens" ) )
		return;
	NeuroProbe().ShowPanel( 'skills' );
	NeuroProbe().SlotMutagen( id, slot );
}

exec function neuro_remove_mutagen( slot : int )
{
	if( NeuroProbe().CiriCant( "Mutagens" ) )
		return;
	NeuroProbe().ShowPanel( 'skills' );
	NeuroProbe().RemoveMutagen( slot );
}
