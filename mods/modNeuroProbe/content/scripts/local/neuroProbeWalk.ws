// Neuro probe: walking. The walk state (routes: the hidden guide, the grid planner, the direct
// short-walk check) and Follow, which steers Geralt along a route. Split out of neuroProbe.ws so the
// pathfinding can be read and changed on its own; CNeuroProbe and its other states stay there.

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
		parent.WalkPin( goal, false );		// a pin a cut-short walk left behind
		parent.WalkPin( goal, true );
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
		parent.WalkPin( goal, false );
		if( ok && ( parent.stashTarget || parent.boardTarget || parent.clueTarget || parent.useTarget || parent.lootTarget ) )
			parent.AimCamera( goal );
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
		var t0, sinceBetter, d, best, reach, limit, firstRecovery, left, right, pauseUntil, pauseFrom : float;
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
			// a cutscene or dialogue took over (the game moves Geralt itself; seen in the Kaer Morhen
			// opening): stand by, then go on from wherever it left him, with the clock and the stuck
			// checks starting fresh
			if( theGame.IsDialogOrCutscenePlaying() )
			{
				parent.steerSpeed = 0;
				pauseFrom = parent.Now();
				while( theGame.IsDialogOrCutscenePlaying() && !parent.steerCancelled )
				{
					WatchdogFeed();
					Sleep( 0.25 );
				}
				t0 += parent.Now() - pauseFrom;
				best = 100000.0;
				sinceBetter = 0;
				prevPos = thePlayer.GetWorldPosition();
				parent.steerActive = true;
			}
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
		var ladders : int;
		var laddered : bool;

		world = theGame.GetWorld();
		parent.planPartialOK = true;
		ok = true;
		while( ok && !parent.steerCancelled && hops < 25 && !Reached( thePlayer.GetWorldPosition(), goal, range + 1.0 ) )
		{
			if( parent.walkEntity )
				goal = parent.walkEntity.GetWorldPosition();
			me = thePlayer.GetWorldPosition();
			// map pins may carry a rough height: put the goal on the ground. Only pins: a clue, container,
			// person or object has its real height, and the wide search found the courtyard 21 m under a
			// clue behind a locked door (Kaer Morhen), so the walk headed for the wrong level
			if( !world.NavigationComputeZ( goal, goal.Z - 3.0, goal.Z + 3.0, z ) )
			{
				if( ExactGoal() || !world.NavigationComputeZ( goal, me.Z - 25.0, me.Z + 25.0, z ) )
					z = goal.Z;
			}
			goal.Z = z;
			before = VecDistance2D( me, goal );
			ok = WalkRoute( goal, range );
			// no way on this level to a goal a level up or down: a ladder there, then ask again (twice
			// at most); the guide may try the goal again from the new level
			me = thePlayer.GetWorldPosition();
			if( !ok && parent.failReason == "no_route" && !parent.steerCancelled && ladders < 2 && AbsF( goal.Z - me.Z ) > 2.0 )
			{
				ladders += 1;
				laddered = NPTakeLadder( parent, goal, goal.Z > me.Z );
				parent.steerActive = false;
				if( laddered )
				{
					parent.Notify( "Took a ladder toward " + parent.walkLabel + ": asking for the way again" );
					parent.failReason = "";
					guideFails.Clear();
					ok = true;
					continue;
				}
			}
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
		var instant : array< Vector >;
		var helpers, won : int;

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
		// two helpers on the last two spots (the outer ones, out of furniture pockets) at the same time:
		// the first engine path that reaches Geralt wins, instead of trying the spots one by one
		for( k = 1; k <= 2; k += 1 )
			if( cands.Size() - k > 0 && TW3SE_Lua( NPGuideLua( "NG" + IntToString( k + 1 ), cands[ cands.Size() - k ], true ) ) == "ok" )
				helpers = k;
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
			for( k = 1; k <= helpers && won == 0; k += 1 )
			{
				if( ReadGuidePath( instant, "NG" + IntToString( k + 1 ) ) && GuideEndsHere( instant ) )
					won = k;
				else
					instant.Clear();
			}
			if( won > 0 )
				break;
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
			// the engine's whole route at once: the guide's planned path, if it ends at Geralt (else
			// the follow tree only gets as near as it can, e.g. behind a wall: keep waiting as before)
			if( trail.Size() >= 1 && ReadGuidePath( instant ) )
			{
				if( GuideEndsHere( instant ) )
					break;
				instant.Clear();
			}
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
		if( instant.Size() > 0 )
		{
			// Geralt -> the guide (its path reversed), then back along whatever it walked, then the goal
			for( i = instant.Size() - 1; i >= 0; i -= 1 )
				raw.PushBack( instant[i] );
			if( won > 0 )
				raw.PushBack( cands[ cands.Size() - won ] );
			else
				for( i = trail.Size() - 1; i >= 0; i -= 1 )
					raw.PushBack( trail[i] );
			if( !parent.lastPlanPartial )
				raw.PushBack( goal );
			PruneToCorners( raw, path );
			parent.NPLog( "guide", "instant=" + IntToString( instant.Size() ) + ";secs=" + NPF( spent ) + ";route=" + IntToString( raw.Size() ) + "->" + IntToString( path.Size() ) + " points;spot=" + IntToString( ci + 1 ) + "/" + IntToString( cands.Size() ) + ";helper=" + IntToString( won ) );
			return true;
		}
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
		var k : int;
		var who : string;

		// out of the way: it stops where it met Geralt (often in the doorway he's about to walk
		// through) and has a body, so it stood there as an invisible wall. 30 m back from the goal.
		me = thePlayer.GetWorldPosition();
		away = parent.SnapToWalkable( me + VecNormalize2D( me - parent.walkTarget ) * 30.0 );
		TW3SE_Lua( "if NG and w3.valid(NG) then pcall(function() NG:SetAnimationSpeedMultiplier(1.0) end); if NGID then pcall(function() w3.ai.cancel(NG, NGID) end) end; "
			+ "NG:Teleport({X = " + FloatToStringPrec( away.X, 2 ) + ", Y = " + FloatToStringPrec( away.Y, 2 ) + ", Z = " + FloatToStringPrec( away.Z, 2 ) + ", W = 1}) end; NGID = nil; return ''" );
		// the helpers: parked beside it, not following (a body following Geralt is an invisible wall)
		for( k = 2; k <= 3; k += 1 )
		{
			away.X += 1.5;
			who = "NG" + IntToString( k );
			TW3SE_Lua( "if " + who + " and w3.valid(" + who + ") then " + NPGuideLua( who, away, false ) + " end; return ''" );
		}
	}

	// Does this guide path end at Geralt (within 4 m, about his height, nothing in between)? Else the
	// follow tree only got as near as it could (behind a wall, another level).
	function GuideEndsHere( pts : array< Vector > ) : bool
	{
		var me, q : Vector;

		if( pts.Size() == 0 )
			return false;
		me = thePlayer.GetWorldPosition();
		q = pts[ pts.Size() - 1 ];
		return VecDistance2D( me, q ) <= 4.0 && AbsF( me.Z - q.Z ) < 2.0 && theGame.GetWorld().NavigationLineTest( me, q, 0.4 );
	}

	// The guide's planned path (the engine's navmesh route toward Geralt), read at once instead of
	// waiting for it to walk it: sampled every 0.5 m from where it stands (1.5 m chords cut a corner by
	// ~0.5 m, and a doorway is ~1.5 m wide), sent back as its corners only: a point is kept when the
	// samples since the last kept one stray > 0.15 m off a straight line, or at a height step. Nearest
	// first. Only a guide that is moving has a path (verified 2026-12-01 on a following squire).
	function ReadGuidePath( out pts : array< Vector >, optional who : string ) : bool
	{
		var s, one, rest, a, b, c, tail : string;

		pts.Clear();
		if( who == "" )
			who = "NG";
		s = TW3SE_Lua( "local G = " + who + "; if not (G and w3.valid(G)) then return [[]] end; local ok0, r = pcall(function() "
			+ "local mac = G:GetMovingAgentComponent(); local p, t = {}, {}; for d = 0.5, 250, 0.5 do "
			+ "local ok, v = mac:GetPathPointInDistance(d, {X = 0, Y = 0, Z = 0, W = 0}); if not ok then break end; p[#p + 1] = v end; "
			+ "local function add(v) t[#t + 1] = string.format([[%.2f %.2f %.2f]], v.X, v.Y, v.Z) end; "
			+ "if #p == 0 then return [[]] end; add(p[1]); local L = 1; "
			+ "for i = 2, #p - 1 do local A, C = p[L], p[i + 1]; local dx, dy = C.X - A.X, C.Y - A.Y; "
			+ "local len = math.sqrt(dx * dx + dy * dy) + 0.0001; local bad = math.abs(p[i + 1].Z - p[i].Z) > 0.3; "
			+ "for k = L + 1, i do local q = p[k]; if math.abs((q.X - A.X) * dy - (q.Y - A.Y) * dx) / len > 0.15 then bad = true; break end end; "
			+ "if bad then add(p[i]); L = i end end; "
			+ "if #p > 1 then add(p[#p]) end; return table.concat(t, [[;]]) end); "
			+ "if ok0 then return r end; return [[]]" );
		while( s != "" )
		{
			if( !StrSplitFirst( s, ";", one, rest ) )
			{
				one = s;
				rest = "";
			}
			s = rest;
			if( StrSplitFirst( one, " ", a, tail ) && StrSplitFirst( tail, " ", b, c ) )
				pts.PushBack( Vector( StringToFloat( a ), StringToFloat( b ), StringToFloat( c ), 1.0 ) );
		}
		return pts.Size() > 0;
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
			// stuck on the engine's route: ask the engine again from where he stands (a route costs
			// ~0.25 s now), twice, before the grid planner invents a different one
			for( attempt = 0; attempt < 2 && guided && !ok && !parent.steerCancelled; attempt += 1 )
			{
				guided = GuideRoute( goal, path );
				parent.NPLog( "guide", "requery=" + IntToString( attempt + 1 ) + ";got=" + NPBool( guided ) );
				if( guided && parent.lastPlanPartial )
					ok = Follow( path, 15.0 );
				else if( guided )
					ok = Follow( path, range );
			}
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
				parent.Notify( "No route to " + parent.walkLabel + FloorNote( goal ) );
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

	// The walk's goal is a thing with a real position (not a map pin with a rough height).
	function ExactGoal() : bool
	{
		return parent.walkEntity || parent.talkTarget || parent.boardTarget || parent.clueTarget
			|| parent.useTarget || parent.stashTarget || parent.lootTarget;
	}

	// ", it's 21 m below, on another level: ..." when the goal isn't on Geralt's floor.
	function FloorNote( goal : Vector ) : string
	{
		var me : Vector;
		var dz : float;

		me = thePlayer.GetWorldPosition();
		dz = goal.Z - me.Z;
		if( dz < -4.0 )
			return ": it's " + FloatToStringPrec( -dz, 0 ) + " m below, on another level (stairs elsewhere, or a locked door in the way)";
		if( dz > 4.0 )
			return ": it's " + FloatToStringPrec( dz, 0 ) + " m above, on another level (stairs elsewhere, or a locked door in the way)";
		return "";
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
		// if that gets us at least 10 m closer; the caller walks there and plans again. Not when that
		// spot is on another level: a spot right above a goal 21 m down (Kaer Morhen, behind a locked
		// door) is no progress, and walking there just pushed Geralt into the locked door
		if( goalIdx < 0 && parent.planPartialOK && nearestIdx >= 0 && VecDistance2D( start, goal ) - nearestD > 10.0
			&& AbsF( nearest.Z - goal.Z ) < 4.0 )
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

// ---- following someone: escorts, chases, "follow me", Ciri along the Kaer Morhen walls.
// Geralt keeps close behind along the path the person actually takes (a point every 0.7 m they move),
// so he goes where they went (round a wall, up a ledge) instead of straight at them; with a clear line
// on the same level he cuts straight to them. Their path going up a ledge: the stick counts as the climb
// input (climbOK). A level up or down: a ladder (NPTakeLadder). Stuck at their height: a jump.
// Sprints to catch up, walks the last few metres, waits close behind while they stand. Ends on stop()
// or any other order, a fight, a real stick, or when they're gone or 80 m+ away.
state NeuroProbe_Follow in CNeuroProbe
{
	event OnEnterState( prevStateName : name )
	{
		super.OnEnterState( prevStateName );
		FollowEntry();
	}

	// the walk state's wall check (state functions aren't shared): a ray at chest height
	function WallBetween( a : Vector, b : Vector ) : bool
	{
		var hit, normal : Vector;

		a.Z += 1.5;
		b.Z += 1.5;
		return theGame.GetWorld().StaticTrace( a, b, hit, normal );
	}

	entry function FollowEntry()
	{
		var who : CActor;
		var me, there, aim, last, prev : Vector;
		var crumbs : array< Vector >;
		var i, reached, jumps : int;
		var gap, stuck, jumpAt, lastMove : float;
		var label, why : string;
		var world : CWorld;
		var stoppedTold, climbed : bool;
		var ladderFails : int;
		var aimWas : Vector;
		var bestD, progAt : float;
		var player : CR4Player;

		who = parent.followTarget;
		label = parent.followLabel;
		world = theGame.GetWorld();
		if( !who )
		{
			parent.GotoState( 'NeuroProbe_Idle' );
			return;
		}
		parent.Notify( "Following " + label + ", " + FloatToStringPrec( VecDistance2D( thePlayer.GetWorldPosition(), who.GetWorldPosition() ), 0 )
			+ " m away: close behind, along their path. stop() or any other order ends it" );
		parent.NPLog( "follow", "start=" + NPClean( label ) + ";dist=" + NPF( parent.followDist ) );
		last = who.GetWorldPosition();
		crumbs.PushBack( last );
		prev = thePlayer.GetWorldPosition();
		lastMove = parent.Now();
		progAt = parent.Now();
		bestD = 100000.0;
		jumpAt = -10.0;
		parent.steerCancelled = false;
		parent.steerActive = true;
		while( true )
		{
			Sleep( 0.1 );
			if( parent.steerCancelled || !parent.steerActive )
			{
				why = "interrupted";
				break;
			}
			if( !who || !who.IsAlive() )
			{
				why = "gone";
				break;
			}
			if( theGame.IsDialogOrCutscenePlaying() )
			{
				parent.steerSpeed = 0;
				continue;
			}
			if( thePlayer.IsInCombat() )
			{
				why = "fight";
				break;
			}
			me = thePlayer.GetWorldPosition();
			there = who.GetWorldPosition();
			gap = VecDistance2D( me, there );
			if( gap > 80.0 )
			{
				why = "lost";
				break;
			}
			// their path: a point every 0.7 m they move
			if( VecDistance( there, last ) >= 0.7 )
			{
				crumbs.PushBack( there );
				last = there;
				lastMove = parent.Now();
				stoppedTold = false;
			}
			// points he has reached (the furthest one within 1 m among the next twelve) are done
			reached = -1;
			for( i = 0; i < crumbs.Size() && i < 12; i += 1 )
				if( VecDistance2D( me, crumbs[i] ) < 1.0 && AbsF( me.Z - crumbs[i].Z ) < 1.5 )
					reached = i;
			for( i = 0; i <= reached; i += 1 )
				crumbs.Erase( 0 );
			// same level and nothing in between: straight to them
			if( AbsF( me.Z - there.Z ) < 1.0 && gap < 30.0 && !WallBetween( me, there ) && world.NavigationLineTest( me, there, 0.4 ) )
			{
				crumbs.Clear();
				crumbs.PushBack( there );
			}
			// close behind: stand (an escort stops to talk, or waits for Geralt)
			if( gap <= parent.followDist && AbsF( me.Z - there.Z ) < 1.5 && !WallBetween( me, there ) )
			{
				parent.steerSpeed = 0;
				parent.climbOK = false;
				thePlayer.SetSprintToggle( false );
				progAt = parent.Now();
				if( !stoppedTold && parent.Now() - lastMove > 15.0 )
				{
					stoppedTold = true;
					parent.Notify( label + " has stopped here. Still following: stop() or another order ends it" );
				}
				prev = me;
				continue;
			}
			if( crumbs.Size() == 0 )
				crumbs.PushBack( there );
			aim = crumbs[0];
			parent.steerHeading = VecHeading( aim - me );
			parent.steerSpeed = 1.0;
			if( gap < 5.0 && aim.Z > me.Z - 1.0 )
				parent.steerSpeed = 0.6;		// walk the last metres (not at a drop: walking stops at ledge edges)
			parent.steerActive = true;
			parent.climbOK = aim.Z > me.Z + 0.8 && aim.Z < me.Z + 3.0;	// their path goes up a low ledge here
			thePlayer.SetSprintToggle( gap > 7.0 && !thePlayer.IsInInterior() );
			// stuck = no progress toward the point (height counted) for that long; moving about doesn't
			// count (under a point a level up he circled for a minute)
			if( VecDistance( aim, aimWas ) > 0.1 )
			{
				aimWas = aim;
				bestD = 100000.0;
			}
			if( VecDistance( me, aim ) < bestD - 0.5 )
			{
				bestD = VecDistance( me, aim );
				progAt = parent.Now();
			}
			stuck = parent.Now() - progAt;
			prev = me;
			// their path is a level up: a ladder as soon as he's under it or stuck; a level down: once
			// running off the edge didn't work (twice at most each way before giving ladders up)
			if( ladderFails < 2 && ( ( aim.Z > me.Z + 2.0 && ( stuck > 1.0 || VecDistance2D( me, aim ) < 3.0 ) )
				|| ( aim.Z < me.Z - 2.0 && stuck > 1.5 ) ) )
			{
				climbed = NPTakeLadder( parent, aim, aim.Z > me.Z );
				if( climbed )
					parent.Notify( "Took a ladder after " + label );
				else
					ladderFails += 1;
				progAt = parent.Now();
				bestD = 100000.0;
				prev = thePlayer.GetWorldPosition();
				continue;
			}
			// stuck at about their height: a jump (a gap or a low wall they got over), at most every 2 s
			if( stuck > 1.0 && AbsF( aim.Z - me.Z ) < 1.5 && parent.Now() - jumpAt > 2.0 )
			{
				player = thePlayer;
				player.substateManager.QueueStateExternal( 'Jump' );		// the game's own jump, as the key does
				jumpAt = parent.Now();
				jumps += 1;
				parent.NPLog( "follow", "jump=" + IntToString( jumps ) + ";gap=" + NPF( gap ) + ";dz=" + NPF( aim.Z - me.Z ) );
			}
			if( stuck > 8.0 )
			{
				why = "stuck";
				break;
			}
		}
		parent.steerSpeed = 0;
		parent.climbOK = false;
		thePlayer.SetSprintToggle( false );
		parent.NPLog( "follow", "end=" + why + ";jumps=" + IntToString( jumps ) );
		if( why == "gone" )
			parent.Notify( "Stopped following " + label + ": they're gone" );
		else if( why == "fight" )
			parent.Notify( "Stopped following " + label + " for a fight: follow again after it" );
		else if( why == "lost" )
			parent.Notify( "Lost " + label + ": more than 80 m ahead. walk_to or follow_quest to catch up" );
		else if( why == "stuck" )
			parent.Notify( "Stuck following " + label + ", " + FloatToStringPrec( gap, 0 ) + " m behind: try walk_to them, or another way" );
		if( why != "interrupted" )
		{
			parent.steerActive = false;
			parent.followTarget = NULL;
			if( parent.GetCurrentStateName() == 'NeuroProbe_Follow' )
				parent.GotoState( 'NeuroProbe_Idle' );
		}
	}
}

// ---- ladders, for walks and follow: the ladder toward a goal a level up or down. Up: one whose foot is
// on his level; down: one whose foot is 1.5 m+ below him and not below the goal's level, within 15 m.
// He walks to it (up: 1.5 m in front of its face, its heading points to the side you climb from; down:
// next to it), then the interact input counts as pressed while he faces it (probe.ladderOK, see the
// CExplorationInput wrapper): the game mounts it exactly as on E. Toward its face climbs, away climbs
// down. Done once he has moved 1.5 m+ that way and stopped. False: no ladder, or it didn't take him.
latent function NPTakeLadder( probe : CNeuroProbe, target : Vector, goUp : bool ) : bool
{
	var ents : array< CGameplayEntity >;
	var i, best : int;
	var me, lp, foot, face : Vector;
	var score, bestScore, spent, z0, far, still : float;
	var player : CR4Player;

	player = thePlayer;
	me = thePlayer.GetWorldPosition();
	FindGameplayEntitiesInRange( ents, thePlayer, 25.0, 20, '', 0, NULL, 'W3LadderInteraction' );
	best = -1;
	for( i = 0; i < ents.Size(); i += 1 )
	{
		lp = ents[i].GetWorldPosition();
		if( goUp && AbsF( lp.Z - me.Z ) > 2.0 )
			continue;		// its foot isn't on his level
		if( !goUp && ( lp.Z > me.Z - 1.5 || lp.Z < target.Z - 2.0 || VecDistance2D( me, lp ) > 15.0 ) )
			continue;		// doesn't lead down from here to about the goal's level
		score = VecDistance2D( me, lp ) + VecDistance2D( lp, target );
		if( best < 0 || score < bestScore )
		{
			best = i;
			bestScore = score;
		}
	}
	if( best < 0 )
	{
		probe.NPLog( "ladder", "none;found=" + IntToString( ents.Size() ) + ";up=" + NPBool( goUp ) );
		return false;
	}
	lp = ents[best].GetWorldPosition();
	face = ents[best].GetHeadingVector();
	foot = lp + face * 1.5;
	if( !goUp )
		foot = lp + face * 0.6;		// beside its top (the entity sits at the foot, the top is above it)
	foot.Z = me.Z;
	probe.NPLog( "ladder", "go=" + NPF( VecDistance2D( me, lp ) ) + "m;up=" + NPBool( goUp ) + ";at=" + NPF( lp.X ) + " " + NPF( lp.Y ) + " " + NPF( lp.Z ) );
	probe.climbOK = false;
	while( spent < 8.0 && VecDistance2D( thePlayer.GetWorldPosition(), foot ) > 0.5 && !probe.steerCancelled )
	{
		me = thePlayer.GetWorldPosition();
		probe.steerHeading = VecHeading( foot - me );
		probe.steerSpeed = 0.6;
		probe.steerActive = true;
		Sleep( 0.1 );
		spent += 0.1;
	}
	me = thePlayer.GetWorldPosition();
	if( VecDistance2D( me, foot ) > 1.5 )
	{
		probe.NPLog( "ladder", "unreached=" + NPF( VecDistance2D( me, foot ) ) );
		return false;		// couldn't get to it (scaffolding, walls)
	}
	z0 = me.Z;
	spent = 0;
	probe.climbOK = goUp;
	probe.ladderOK = true;
	while( spent < 14.0 && !probe.steerCancelled )
	{
		me = thePlayer.GetWorldPosition();
		// on it (the exploration interaction runs, or he has moved): the interact input goes back to the
		// real key, which on a ladder means letting go
		if( probe.ladderOK && ( player.substateManager.GetStateCur() == 'Interaction' || AbsF( me.Z - z0 ) >= 0.3 ) )
			probe.ladderOK = false;
		if( goUp || AbsF( me.Z - z0 ) < 0.3 )
			probe.steerHeading = VecHeading( lp - foot );		// toward its face: mounts it, then climbs up
		else
			probe.steerHeading = VecHeading( face );		// on it, going down: pull back
		probe.steerSpeed = 0.6;
		probe.steerActive = true;
		Sleep( 0.1 );
		spent += 0.1;
		if( ( goUp && me.Z - z0 > far + 0.05 ) || ( !goUp && z0 - me.Z > far + 0.05 ) )
		{
			far = AbsF( me.Z - z0 );
			still = 0;
		}
		else
			still += 0.1;
		if( far > 1.5 && still >= 1.0 )
			break;
	}
	probe.ladderOK = false;
	probe.climbOK = false;
	me = thePlayer.GetWorldPosition();
	probe.NPLog( "ladder", "moved=" + NPF( me.Z - z0 ) + ";secs=" + NPF( spent ) );
	return far > 1.5;
}
