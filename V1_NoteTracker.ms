/*
================================================================================
	V1_NoteTracker.ms  -  Note Tracker for 3ds Max 2026
================================================================================

	WHAT IT DOES
	Scenes get slow and bloated when note tracks pile up, mostly under the
	Track View global track "Max MotionClip Manager". This tool:
	  - checks the scene for note tracks when a scene opens, after a merge,
	    on File > New / Reset, and after every autobackup;
	  - shows the result as a small status light (red = note tracks found,
	    green = clean, grey = unknown). The light is drawn by
	    V1_NoteTracker.py, which this file starts at the end;
	  - offers a "Clean" popup that removes the note tracks, with a progress
	    bar, a log and a result summary.

	INSTALL
	  Drag dist\V1_Scripts_NoteTracker.mzp onto a 3ds Max viewport.
	  The mzp runs this file once. This file then copies itself and
	  V1_NoteTracker.py into your user startup scripts folder
	  (getDir #userStartupScripts), so it loads at every Max start.
	  Buttons: Customize > Customize User Interface > Toolbars,
	  category "V1_Scripts": "Note Tracks" (clean popup) and
	  "Check Notes" (check now).

	UNINSTALL
	  Delete V1_NoteTracker.ms and V1_NoteTracker.py from the user startup
	  scripts folder (in the Listener: getDir #userStartupScripts), then
	  restart Max.

	REBUILD THE MZP
	  Run tools\build-mzp.ps1 (it packs install\mzp.run, this file and the
	  .py into dist\V1_Scripts_NoteTracker.mzp).

	SCENE SAFETY (promises this file keeps)
	  - Checking only reads. A check calls hasNoteTracks, numNoteTracks,
	    getSubAnim, getSubAnimName, getHandleByAnim, numSubs, getPropNames,
	    getProperty, trackViewNodes[...] and reads .object / .controller.
	    Nothing in a check writes, and a check never calls getNoteTrack.
	  - The tool never creates note tracks, nodes, controllers, modifiers,
	    custom attributes, persistent globals or persistent callbacks.
	    Nothing of the tool is stored inside the .max file.
	  - It never touches units, system scale, transforms, selection, current
	    time, animation range, animate mode, viewports, render settings or
	    the undo stack during a check.
	  - A check run by an event, the light or a toolbar button does not leave
	    the scene marked as changed: it records getSaveRequired() before and,
	    if the check itself flipped it, puts it back. (The popup's own check
	    skips this, see detect.)
	  - During a save event (autobackup) only the read-only check runs, and
	    nothing at all runs in any pre-save event.
	  - Only the Clean button changes the scene, and it only removes note
	    tracks (plus the whole Max MotionClip Manager controller, the
	    studio's known fix). The popup shows what will be removed first,
	    can save a backup first, marks the scene as changed afterwards so Max
	    asks to save, and the clean cannot be undone because gc() clears the
	    undo stack.

	MAP OF THIS FILE
	  Section 1  SETTINGS            every value you may want to change
	  Section 2  RESULT RECORD       what a clean returns
	  Section 3  CORE                the V1NoteTrackCore struct:
	               3a small helpers (logging, names, progress)
	               3b scanning (global tracks, fast check, deep walk)
	               3c detect (read-only check)
	               3d clean (the only part that changes the scene)
	               3e light, events, popup, install
	  Section 4  CLEAN POPUP         the MAXScript dialog
	  Section 5  TOOLBAR BUTTONS     two macroScripts, category V1_Scripts
	  Section 6  START UP            create the tool, register events,
	                                 self-install, first check, start light

	MAXSCRIPT RULES FOLLOWED IN THIS FILE (so edits do not break it)
	  - Every local is declared at the top of its function, never inside an
	    if or loop block (Max 2026 can fail with
	    "Bad free thunk local member index" otherwise).
	  - No reserved words as names (on, off, to, by, in, at, as, of, do,
	    with, undo, set, ok, tool ...).
	  - MAXScript names ignore case, so no two names differ only by case.
	  - Strings run by callbacks contain no double quotes.
	  - No "return" inside loops that run many times: MAXScript implements
	    return as an exception, which is slow.
	  - A function is defined before any function that calls it.
================================================================================
*/


-- Declared first so functions compiled below refer to these globals.
global gV1NoteTrack
global V1NoteTrackerRollout

-- If this file is run again while the popup is open, close the old popup
-- before the rollout is redefined (redefining an open rollout misbehaves).
try (destroyDialog V1NoteTrackerRollout) catch ()


/*==============================================================================
	SECTION 1  -  SETTINGS
	Change values here. Nothing tunable is hidden further down.
==============================================================================*/
struct V1NoteTrackerSettings
(
	-- Version shown in the popup title. Any text.
	toolVersion = "1.0",

	-- When a scene opens (or is merged in): true = also walk the whole scene
	-- (objects, modifiers, materials); false = only the fast check of the
	-- Track View global tracks. Default false: the fast check already covers
	-- the global tracks where this studio's problem lives, while the deep walk
	-- touches every animatable in the scene, so it is opt-in at load.
	-- Clicking the dot or opening the popup still runs a deep check.
	deepCheckOnLoad = false,

	-- After an autobackup: true = deep walk; false = only the fast check of
	-- the global tracks (recommended, autobackups happen often).
	deepCheckOnAutobackup = false,

	-- A deep check started by an event, the light or a toolbar button stops
	-- after this many seconds so Max never hangs; the light then shows what
	-- was found so far (grey if nothing was found yet). Any number of
	-- seconds; 0 = no limit. (The popup's check and Clean never use a limit.)
	deepCheckMaxSeconds = 3.0,

	-- Default state of the popup's "Save a backup first" checkbox. true / false.
	backupBeforeClean = true,

	-- Backup file name is <scene name><backupSuffix><yyyyMMdd_HHmmss>.max,
	-- saved next to the scene, or in Max's autoback folder if the scene was
	-- never saved. Any text that is valid in a file name.
	backupSuffix = "_preNoteTracks_",

	-- Track View global tracks whose WHOLE controller is deleted by Clean
	-- (the studio's known fix). Write each name the way Track View shows it,
	-- with spaces as underscores, e.g. "Max_MotionClip_Manager": it is used
	-- as trackViewNodes[#Max_MotionClip_Manager] exactly like the known-good
	-- snippet, and also matched ignoring case against the global track list.
	-- NEVER add "Anim_Layer_Control_Manager" here: deleting that controller
	-- breaks animation layers. Every other track only gets its note tracks
	-- removed, its controller is kept.
	wholeControllerNames = #("Max_MotionClip_Manager"),

	-- Also check after File > Merge (merging is a suspected source of the
	-- piled-up note tracks). true / false.
	checkOnMerge = true,

	-- Print one "NoteTracker: ..." line in the MAXScript Listener per check
	-- and per clean step. true / false. (ERROR lines are always printed.)
	printToListener = true,

	-- How many "where" lines a check keeps (for the light tooltip and the
	-- popup). Any whole number of 1 or more. The Python setting
	-- TOOLTIP_WHERE_LINE_LIMIT in V1_NoteTracker.py should be one more than
	-- this (room for the "... and N more" line).
	whereListLength = 10,

	-- Safety cap for the fast check: it stops after visiting this many
	-- tracks. Any whole number; 5000 keeps the fast check well under 0.1 s.
	fastCheckVisitLimit = 5000
)


/*==============================================================================
	SECTION 2  -  RESULT RECORD
	What clean() returns. Defined before the core so the core can build it.
==============================================================================*/
struct V1NoteTrackResult
(
	found = 0,      -- note tracks found before cleaning
	deleted = 0,    -- note tracks removed
	left = 0,       -- note tracks still there after cleaning (measured, not guessed)
	seconds = 0.0,  -- how long the clean took
	errors = #()    -- short text for every problem met (clean gives each result its own new array)
)


/*==============================================================================
	SECTION 3  -  CORE
	One instance of this struct lives in the global gV1NoteTrack.
	The member names lastCount, lastWhere, lastDeep, lastCapped, checkNow,
	openCleanDialog and toolVersion are read by V1_NoteTracker.py: keep them.
==============================================================================*/
struct V1NoteTrackCore
(
	-- ---- state (read by the light; do not rename) --------------------------
	settings = undefined,     -- a V1NoteTrackerSettings, set at start up (Section 6)
	toolVersion = "",         -- copied from settings at start up
	sourceFile = undefined,   -- full path of this .ms while it was loading
	busy = false,             -- true while a check or clean runs (re-entry guard)
	lastCount = -1,           -- note tracks found by the last check; -1 = unknown or error
	lastWhere = #(),          -- short strings saying where they are (or why unknown)
	lastDeep = false,         -- true if the last check walked the whole scene
	lastCapped = false,       -- true if the last check stopped at its time limit
	lastSeconds = 0.0,        -- how long the last check took
	lastGlobalRoute = "",     -- which route read the global tracks: "index", "property" or "none"


	-- =========================================================================
	-- 3a  SMALL HELPERS
	-- =========================================================================

	-- logLine: prints "NoteTracker: <text>" in the Listener if printToListener is on.
	-- Takes: text (string). Returns: ok.
	fn logLine text =
	(
		if settings == undefined or settings.printToListener do format "NoteTracker: %\n" text
		ok
	),

	-- logError: always prints "NoteTracker: ERROR: <text>", whatever the settings say.
	-- Takes: text (string). Returns: ok.
	fn logError text =
	(
		format "NoteTracker: ERROR: %\n" text
		ok
	),

	-- isQuiet: true when Max runs in quiet / batch mode (no UI should open).
	-- Takes: nothing. Returns: true / false.
	fn isQuiet =
	(
		try (GetQuietMode()) catch (false)
	),

	-- normName: turns a track name into lower case with spaces as underscores,
	-- so "Max MotionClip Manager" and #Max_MotionClip_Manager compare equal.
	-- Takes: a name or string. Returns: string.
	fn normName trackName =
	(
		substituteString (toLower (trackName as string)) " " "_"
	),

	-- withSlash: adds a trailing backslash to a folder path if it has none.
	-- Takes: folder path (string). Returns: string.
	fn withSlash folderPath =
	(
		local fixedPath
		fixedPath = substituteString folderPath "/" "\\"
		if fixedPath.count > 0 and fixedPath[fixedPath.count] != "\\" do fixedPath += "\\"
		fixedPath
	),

	-- sameFolder: compares two folder paths ignoring case, / versus \ and a
	-- trailing backslash. Takes: two paths. Returns: true / false.
	fn sameFolder pathA pathB =
	(
		(toLower (withSlash pathA)) == (toLower (withSlash pathB))
	),

	-- reportProgress: passes progress to a progress function, if one was given.
	-- Takes: progressFn (a function taking pct and msg, or undefined),
	--        pct (0..100), msg (string).
	-- Returns: false only if the progress function returned false (= stop).
	fn reportProgress progressFn pct msg =
	(
		local keepGoing = true
		if progressFn != undefined do keepGoing = try ((progressFn pct msg) != false) catch (true)
		keepGoing
	),

	-- subCtrl / subObj: read .controller / .object of a sub-anim.
	-- Reading only: a sub-anim without a controller gives undefined and
	-- nothing is created. Takes: any value. Returns: the value or undefined.
	fn subCtrl subAnimValue = ( try (subAnimValue.controller) catch (undefined) ),
	fn subObj subAnimValue = ( try (subAnimValue.object) catch (undefined) ),

	-- noteTrackCount: how many note tracks a value carries (read-only).
	-- Not gated on isKindOf MAXWrapper: the help puts Track View nodes outside
	-- MAXWrapper, so we simply try and treat a failure as 0.
	-- Takes: anything. Returns: integer (0 for undefined or non-animatables).
	fn noteTrackCount anim =
	(
		local trackCount = 0
		if anim != undefined do
			trackCount = try (if hasNoteTracks anim then numNoteTracks anim else 0) catch (0)
		trackCount
	),


	-- =========================================================================
	-- 3b  SCANNING (read-only)
	-- A "hit" is #(animatable, where-text, note track count).
	-- "seen" is a Dictionary of animatable handles already visited, so shared
	-- (instanced) controllers are counted once and loops are not walked twice.
	-- =========================================================================

	-- visitOne: looks at one value once.
	-- Takes: anim, seen (Dictionary #integer).
	-- Returns: its note track count, or -1 if it is undefined or was already
	--          visited (then the caller must not walk into it again).
	-- A value without a handle (e.g. a Track View node) cannot be remembered;
	-- it is counted anyway. That cannot loop forever: everything below it has
	-- a handle and is only walked once.
	fn visitOne anim seen =
	(
		local handle, trackCount
		trackCount = -1
		if anim != undefined do
		(
			-- getHandleByAnim is a stable id for the animatable; cast to a plain
			-- integer so it fits a Dictionary with #integer keys.
			handle = try ((getHandleByAnim anim) as integer) catch (undefined)
			if handle == undefined then trackCount = noteTrackCount anim
			else if not (hasDictValue seen handle) do
			(
				putDictValue seen handle true
				trackCount = noteTrackCount anim
			)
		)
		trackCount
	),

	-- isTrackValue: true for values that can be a Track View track: a SubAnim,
	-- a MAXWrapper (controller etc.) or a Track View node. Used to ignore plain
	-- properties such as a node's name text. Takes: any value. Returns: true / false.
	fn isTrackValue someValue =
	(
		(classOf someValue == SubAnim) or (isKindOf someValue MAXWrapper) \
			or ((classOf someValue) as string == "MAXTVNode")
	),

	-- readGlobalTracks: lists the Track View global tracks (the children of the
	-- World node trackViewNodes: Max MotionClip Manager, Anim Layer Control
	-- Manager, Retimer Manager, Global Tracks, Environment ...).
	-- The help documents these children only "as properties" and does not say
	-- numSubs / getSubAnim work on trackViewNodes, so two routes are tried:
	--   (a) index route:    trackViewNodes.numSubs, trackViewNodes[i], getSubAnimName
	--   (b) property route: getPropNames trackViewNodes, getProperty
	-- The first route that gives a non-empty list wins. It is stored in
	-- lastGlobalRoute so you can see in the Listener which one worked.
	-- Takes: nothing. Returns: array of #(name string, child value); empty if
	--        no route worked (callers then report "unknown", never "clean").
	fn readGlobalTracks =
	(
		local tracks, childCount, index, childValue, childName, propNames, propIndex
		tracks = #()
		lastGlobalRoute = "none"

		-- (a) index route
		childCount = try (trackViewNodes.numSubs) catch (0)
		if childCount == undefined do childCount = 0
		for index = 1 to childCount do
		(
			childValue = try (trackViewNodes[index]) catch (undefined)
			if childValue == undefined do childValue = try (getSubAnim trackViewNodes index) catch (undefined)
			childName = try ((getSubAnimName trackViewNodes index) as string) catch ("track " + (index as string))
			if childValue != undefined and (isTrackValue childValue) do append tracks #(childName, childValue)
		)
		if tracks.count > 0 then lastGlobalRoute = "index"
		else
		(
			-- (b) property route
			propNames = try (getPropNames trackViewNodes) catch (#())
			if propNames == undefined do propNames = #()
			for propIndex = 1 to propNames.count do
			(
				childValue = try (getProperty trackViewNodes propNames[propIndex]) catch (undefined)
				if childValue != undefined and (isTrackValue childValue) do
					append tracks #(propNames[propIndex] as string, childValue)
			)
			if tracks.count > 0 do lastGlobalRoute = "property"
		)
		tracks
	),

	-- trackCandidates: the animatables to look at for one global track value.
	-- A SubAnim gives its .controller and .object; any other value (a
	-- controller or Track View node from the property route) gives itself and
	-- its .controller if it has one. Takes: a value. Returns: array (may hold undefined).
	fn trackCandidates trackValue =
	(
		local candidates = #()
		if trackValue != undefined do
		(
			if classOf trackValue == SubAnim then candidates = #(subCtrl trackValue, subObj trackValue)
			else candidates = #(trackValue, subCtrl trackValue)
		)
		candidates
	),

	-- findManagerController: finds the controller of a global track named in
	-- wholeControllerNames, e.g. "Max_MotionClip_Manager".
	-- First tries EXACTLY the studio's known-good snippet route,
	--   trackViewNodes[#Max_MotionClip_Manager].controller
	-- because that is the one thing known to work in their Max. If that gives
	-- nothing, looks the name up (ignoring case) in the global track list.
	-- Takes: trackName (string), globalTracks (from readGlobalTracks).
	-- Returns: the controller, or undefined if there is no such track.
	fn findManagerController trackName globalTracks =
	(
		local ctrl, index, childValue
		-- a missing name may throw or give undefined; both end as undefined here
		ctrl = try ((trackViewNodes[(trackName as name)]).controller) catch (undefined)
		index = 1
		while ctrl == undefined and index <= globalTracks.count do
		(
			if (normName globalTracks[index][1]) == (normName trackName) do
			(
				childValue = globalTracks[index][2]
				ctrl = subCtrl childValue
				if ctrl == undefined and (try (isController childValue) catch (false)) do ctrl = childValue
			)
			index += 1
		)
		ctrl
	),

	-- walkFrom: walks one value and everything below it (its sub-anims, their
	-- controllers and objects, and so on), adding a hit for every animatable
	-- with note tracks. Uses its own stack instead of recursion so very deep
	-- hierarchies cannot overflow the MAXScript stack.
	-- Takes: startValue, rootLabel (start of the where-text), hits, seen,
	--        deadline (timeStamp() value to stop at, 0 = no limit).
	-- Returns: #done, or #capped if the deadline passed.
	fn walkFrom startValue rootLabel hits seen deadline =
	(
		local stack, anim, trackCount, subCount, subIndex, subValue, status
		status = #done
		stack = #(startValue)
		while status == #done and stack.count > 0 do
		(
			anim = stack[stack.count]
			deleteItem stack stack.count
			trackCount = visitOne anim seen
			if trackCount > 0 do append hits #(anim, rootLabel + " > " + ((classOf anim) as string), trackCount)
			-- walk into children only the first time we meet this animatable
			if trackCount >= 0 do
			(
				subCount = try (anim.numSubs) catch (0)
				if subCount == undefined do subCount = 0
				for subIndex = 1 to subCount do
				(
					subValue = try (getSubAnim anim subIndex) catch (undefined)
					if subValue != undefined do
					(
						append stack (subCtrl subValue)
						append stack (subObj subValue)
					)
				)
			)
			-- timeStamp() is milliseconds since midnight; a walk running across
			-- midnight would just not stop at its limit, which is harmless.
			if deadline > 0 and timeStamp() > deadline do status = #capped
		)
		status
	),

	-- fastScan: the cheap check. Looks at:
	--   1. each track in wholeControllerNames (found by the snippet route),
	--      walked completely (these managers are small);
	--   2. every Track View global track from readGlobalTracks (MotionClip,
	--      Anim Layer and Retimer managers, Global Tracks, Environment ...)
	--      and one level below each;
	--   3. the scene root node itself (not the objects under it).
	-- Stops at fastCheckVisitLimit visits.
	-- Takes: hits (array, added to), seen (Dictionary), globalTracks.
	-- Returns: how many global tracks could be read (0 = none could: the
	--          caller must report "unknown", never "clean").
	fn fastScan hits seen globalTracks =
	(
		local tracksRead, index, ctrl, trackIndex, trackName, candidates, ci, anim, trackCount
		local subCount, subIndex, grandSub, grandAnims, gi, visits, visitLimit
		visits = 0
		visitLimit = settings.fastCheckVisitLimit
		tracksRead = globalTracks.count

		-- 1. the managers whose whole controller Clean deletes
		for index = 1 to settings.wholeControllerNames.count do
		(
			ctrl = findManagerController settings.wholeControllerNames[index] globalTracks
			if ctrl != undefined do
			(
				walkFrom ctrl settings.wholeControllerNames[index] hits seen 0
				-- counts as read even if readGlobalTracks found no route
				if globalTracks.count == 0 do tracksRead += 1
			)
		)

		-- 2. every global track and one level below it
		for trackIndex = 1 to globalTracks.count do
		(
			trackName = globalTracks[trackIndex][1]
			candidates = trackCandidates globalTracks[trackIndex][2]
			for ci = 1 to candidates.count do
			(
				anim = candidates[ci]
				trackCount = visitOne anim seen
				visits += 1
				if trackCount > 0 do append hits #(anim, trackName, trackCount)
				-- one level deeper, but only into something not seen before
				if trackCount >= 0 and visits < visitLimit do
				(
					subCount = try (anim.numSubs) catch (0)
					if subCount == undefined do subCount = 0
					for subIndex = 1 to subCount while visits < visitLimit do
					(
						grandSub = try (getSubAnim anim subIndex) catch (undefined)
						if grandSub != undefined do
						(
							grandAnims = #(subCtrl grandSub, subObj grandSub)
							for gi = 1 to 2 do
							(
								trackCount = visitOne grandAnims[gi] seen
								visits += 1
								if trackCount > 0 do
									append hits #(grandAnims[gi], trackName + " > " + ((try (getSubAnimName anim subIndex) catch ("?")) as string), trackCount)
							)
						)
					)
				)
			)
		)

		-- 3. the scene root node itself
		trackCount = visitOne rootNode seen
		if trackCount > 0 do append hits #(rootNode, "Scene root", trackCount)

		tracksRead
	),

	-- fullScan: deep walk. Starts from the scene root, then each global
	-- track's .controller / .object (from readGlobalTracks, not from
	-- trackViewNodes itself, which may not behave as an animatable), then
	-- every object (transform, modifiers, base object, materials, maps).
	-- Takes: hits, seen, globalTracks, progressFn (or undefined), pctFrom,
	--        pctTo (progress range to report in), maxSeconds (0 or undefined = no limit).
	-- Returns: #done, #capped (time limit hit) or #cancelled (progressFn said stop).
	fn fullScan hits seen globalTracks progressFn pctFrom pctTo maxSeconds =
	(
		local roots, labels, trackIndex, candidates, ci, sceneObjects, oi, rootIndex
		local lastReport, nowTime, deadline, status
		if maxSeconds == undefined do maxSeconds = 0
		deadline = if maxSeconds > 0 then (timeStamp() + maxSeconds * 1000.0) else 0
		status = #done

		roots = #(rootNode)
		labels = #("Scene root")
		for trackIndex = 1 to globalTracks.count do
		(
			candidates = trackCandidates globalTracks[trackIndex][2]
			for ci = 1 to candidates.count do
			(
				if candidates[ci] != undefined do
				(
					append roots candidates[ci]
					append labels globalTracks[trackIndex][1]
				)
			)
		)
		sceneObjects = objects as array
		for oi = 1 to sceneObjects.count do
		(
			append roots sceneObjects[oi]
			append labels sceneObjects[oi].name
		)

		lastReport = timeStamp()
		rootIndex = 1
		while status == #done and rootIndex <= roots.count do
		(
			status = walkFrom roots[rootIndex] labels[rootIndex] hits seen deadline
			-- report progress at most 5 times a second (reporting is slow)
			nowTime = timeStamp()
			if status == #done and (nowTime - lastReport) > 200 do
			(
				lastReport = nowTime
				if not (reportProgress progressFn (pctFrom + (pctTo - pctFrom) * rootIndex / roots.count) \
					("Scanning " + (rootIndex as string) + " of " + (roots.count as string))) do status = #cancelled
			)
			rootIndex += 1
		)
		status
	),

	-- summarizeHits: adds up the hits and builds the short "where" list.
	-- Takes: hits. Returns: #(total count, array of short strings).
	fn summarizeHits hits =
	(
		local total, whereList, index, listLength
		total = 0
		whereList = #()
		listLength = settings.whereListLength
		for index = 1 to hits.count do
		(
			total += hits[index][3]
			if whereList.count < listLength do
				append whereList (hits[index][2] + ": " + (hits[index][3] as string))
		)
		if hits.count > listLength do
			append whereList ("... and " + ((hits.count - listLength) as string) + " more tracks")
		#(total, whereList)
	),


	-- =========================================================================
	-- 3c  DETECT (read-only; safe inside file-open and post-save events)
	-- =========================================================================

	-- detect: counts the note tracks in the scene. Changes nothing.
	-- Takes: full: (true = deep walk too), progressFn: (or undefined),
	--        maxSeconds: (limit for the deep walk, 0 = none).
	-- Returns: #(count, whereList). count = -1 when unknown or on error.
	-- Also stores lastCount, lastWhere, lastDeep, lastCapped, lastSeconds.
	-- Never reports clean when it could not look: if no global track could be
	-- read, or a time-limited check found nothing before its limit, the count
	-- is -1 (grey light) with a lastWhere line saying why.
	-- If a check or clean is already running it returns the last result
	-- instead (busy guard: e.g. the backup save inside clean fires a save
	-- event, which must not start a second check).
	fn detect full:false progressFn:undefined maxSeconds:0 =
	(
		local answer, startTime, seen, hits, summary, wasDirty, scanStatus, globalTracks, tracksRead, problem
		if busy then answer = #(lastCount, lastWhere)
		else
		(
			busy = true
			startTime = timeStamp()
			scanStatus = #done
			-- remember the "scene changed" flag so we can prove we left it alone
			wasDirty = try (getSaveRequired()) catch (true)
			try
			(
				seen = Dictionary #integer
				hits = #()
				-- undo off: nothing here writes, this only makes sure no undo
				-- record could ever be made by a check
				with undo off
				(
					globalTracks = readGlobalTracks()
					tracksRead = fastScan hits seen globalTracks
					if full do scanStatus = fullScan hits seen globalTracks progressFn 0 100 maxSeconds
				)
				summary = summarizeHits hits
				lastCount = summary[1]
				lastWhere = summary[2]
				-- No global track readable: never call that clean. If note tracks
				-- were found elsewhere the count stays (red is still true);
				-- if nothing was found the result is unknown (grey).
				if tracksRead == 0 do
				(
					problem = "the Track View global tracks could not be read"
					logError problem
					if lastCount == 0 do lastCount = -1
					insertItem problem lastWhere 1
				)
			)
			catch
			(
				lastCount = -1
				lastWhere = #("check failed: " + (getCurrentException()))
				logError lastWhere[1]
			)
			-- Put the "scene changed" flag back if the check itself flipped it.
			-- Only when no progress function was given: the popup pumps window
			-- messages during its check, so the user could have made a real edit
			-- meanwhile, which must stay flagged. Kept this narrow also because
			-- since Max 2023 setSaveRequired false clears the autobackup-required
			-- flag too.
			if progressFn == undefined and not wasDirty and (try (getSaveRequired()) catch (false)) do try (setSaveRequired false) catch ()
			lastDeep = full
			lastCapped = (scanStatus != #done)
			-- a check that stopped early and found nothing has not shown the
			-- scene is clean: grey, not green
			if lastCapped and lastCount == 0 do
			(
				lastCount = -1
				insertItem "the check stopped at its time limit before finishing, nothing found so far" lastWhere 1
			)
			lastSeconds = (timeStamp() - startTime) / 1000.0
			busy = false
			logLine ((if full then "deep" else "fast") + " check: " + (lastCount as string) + " note track(s) in " \
				+ (lastSeconds as string) + " s, global tracks read by route: " + lastGlobalRoute \
				+ (if lastCapped then " (stopped at time limit, partial)" else ""))
			answer = #(lastCount, lastWhere)
		)
		answer
	),


	-- =========================================================================
	-- 3d  CLEAN (the ONLY part of this file that changes the scene)
	-- =========================================================================

	-- backupPathFor: builds the backup file path for the open scene.
	-- <scene folder or autoback folder>\<scene name><backupSuffix><yyyyMMdd_HHmmss>.max
	-- Takes: nothing. Returns: string.
	fn backupPathFor =
	(
		local stamp, folder, baseName
		stamp = ((dotNetClass "System.DateTime").Now).ToString "yyyyMMdd_HHmmss"
		folder = if maxFilePath != "" then maxFilePath else (withSlash (getDir #autoback))
		baseName = if maxFileName != "" then (getFilenameFile maxFileName) else "Untitled"
		folder + baseName + settings.backupSuffix + stamp + ".max"
	),

	-- saveBackup: saves a copy of the scene. Does not change the scene.
	-- useNewFile:false keeps the open scene's own name and path (the working
	-- scene is NOT renamed to the backup) and keeps the backup out of the
	-- recent-files list. clearNeedSaveFlag:false leaves the "scene changed"
	-- flag as it was (it does not set it; clean sets it later itself).
	-- Takes: path. Returns: true if saved.
	fn saveBackup backupPath =
	(
		try (saveMaxFile backupPath useNewFile:false clearNeedSaveFlag:false quiet:true) catch (false)
	),

	-- removeWholeControllers: step (a) of clean, the studio's known fix:
	--   deleteTrackViewController trackViewNodes <Max MotionClip Manager controller>
	-- For each name in wholeControllerNames it deletes the whole controller
	-- when the controller itself OR anything under it has note tracks.
	-- Counting: note tracks under the manager are counted before the delete
	-- and re-counted after (a deleted animatable counts 0). Only animatables
	-- whose note tracks are really gone go into "skip", so step (b) neither
	-- counts them twice nor misses any that survived (e.g. shared elsewhere).
	-- Takes: result (V1NoteTrackResult, updated), skip (Dictionary, added to),
	--        globalTracks. Returns: ok.
	fn removeWholeControllers result skip globalTracks =
	(
		local index, trackName, ctrl, underHits, handles, hitIndex, total, stillThere, countNow
		for index = 1 to settings.wholeControllerNames.count do
		(
			trackName = settings.wholeControllerNames[index]
			ctrl = findManagerController trackName globalTracks
			-- missing track or missing controller: nothing to do, no error
			if ctrl != undefined do
			(
				underHits = #()
				walkFrom ctrl trackName underHits (Dictionary #integer) 0
				total = 0
				handles = #()
				-- handles are read BEFORE the delete: a deleted animatable has none
				for hitIndex = 1 to underHits.count do
				(
					total += underHits[hitIndex][3]
					append handles (try ((getHandleByAnim underHits[hitIndex][1]) as integer) catch (undefined))
				)
				if total > 0 do
				(
					try
					(
						deleteTrackViewController trackViewNodes ctrl
						stillThere = 0
						for hitIndex = 1 to underHits.count do
						(
							countNow = noteTrackCount underHits[hitIndex][1]
							stillThere += countNow
							if countNow == 0 and handles[hitIndex] != undefined do putDictValue skip handles[hitIndex] true
						)
						result.deleted += total - stillThere
						logLine ("removed controller " + trackName + ": " + ((total - stillThere) as string) + " note track(s) gone")
					)
					catch (append result.errors ("deleteTrackViewController " + trackName + ": " + (getCurrentException())))
				)
			)
		)
		ok
	),

	-- removeNoteTracksOn: step (b) for one animatable. Tries the one-call
	-- deleteAllNoteTracks first, then deletes any still there one by one,
	-- last first (deleting from the end keeps the indexes valid).
	-- getNoteTrack is only called with indexes 1..numNoteTracks, so it never
	-- asks for a track that does not exist.
	-- Takes: anim, trackLabel (for errors), result (updated), progressFn, pct.
	-- Returns: true to keep going, false if progressFn asked to stop.
	fn removeNoteTracksOn anim trackLabel result progressFn pct =
	(
		local before, remaining, trackIndex, noteTrack, keepGoing, lastReport, nowTime
		keepGoing = true
		lastReport = timeStamp()
		before = noteTrackCount anim
		-- deleteAllNoteTracks (Max 2024.2+) is documented as needing a NoteTrack
		-- argument, untested; if it throws we use the slower loop below
		try (deleteAllNoteTracks anim) catch ()
		remaining = noteTrackCount anim
		for trackIndex = remaining to 1 by -1 while keepGoing do
		(
			noteTrack = try (getNoteTrack anim trackIndex) catch (undefined)
			if noteTrack != undefined do
				try (deleteNoteTrack anim noteTrack) catch (append result.errors (trackLabel + ": " + (getCurrentException())))
			nowTime = timeStamp()
			if (nowTime - lastReport) > 250 do
			(
				lastReport = nowTime
				keepGoing = reportProgress progressFn pct (trackLabel + ": " + (trackIndex as string) + " note tracks to go")
			)
		)
		result.deleted += before - (noteTrackCount anim)
		keepGoing
	),

	-- clean: removes every note track in the scene.
	-- Steps: deep scan (no time limit) -> optional backup -> (a) delete the
	-- whole MotionClip Manager controller -> (b) remove all other note tracks
	-- -> gc() -> mark the scene changed -> deep re-scan to measure what is left.
	-- Never touches selection, time, units, transforms or anything else.
	-- Runs with undo off: undo records for 100k+ note tracks would cost a lot
	-- of memory, and gc() flushes the undo stack anyway. The backup is the
	-- way back.
	-- Takes: backupPath: (undefined = no backup), progressFn: (fn pct msg).
	-- Returns: a V1NoteTrackResult.
	fn clean backupPath:undefined progressFn:undefined =
	(
		local result, startTime, seen, hits, verifyHits, skip, index, anim, handle, keepGoing, summary
		local scanStatus, globalTracks, tracksRead
		result = V1NoteTrackResult()
		-- a fresh array, so no two results can ever share the default one
		result.errors = #()
		-- busy guard: never run while a check or another clean is running
		if busy then append result.errors "Busy: a check or clean is already running. Try again in a moment."
		else
		(
			busy = true
			startTime = timeStamp()
			keepGoing = true
			try
			(
				-- 1. find everything
				seen = Dictionary #integer
				hits = #()
				reportProgress progressFn 0 "Scanning the scene..."
				globalTracks = readGlobalTracks()
				tracksRead = fastScan hits seen globalTracks
				if tracksRead == 0 do append result.errors "The Track View global tracks could not be read; only objects were cleaned."
				scanStatus = fullScan hits seen globalTracks progressFn 0 30 0
				keepGoing = (scanStatus == #done)
				for index = 1 to hits.count do result.found += hits[index][3]
				logLine ("clean: found " + (result.found as string) + " note track(s) on " + (hits.count as string) + " track(s)")
				if not keepGoing do append result.errors "Stopped during the scan; nothing was deleted."

				-- 2. backup (skipped when there is nothing to clean)
				if keepGoing and result.found > 0 and backupPath != undefined do
				(
					reportProgress progressFn 30 ("Saving backup: " + backupPath)
					if saveBackup backupPath then logLine ("clean: backup saved " + backupPath)
					else
					(
						keepGoing = false
						append result.errors ("Backup failed, nothing was deleted: " + backupPath)
					)
				)

				-- 3. delete
				if keepGoing and result.found > 0 do
				(
					skip = Dictionary #integer
					with undo off
					(
						reportProgress progressFn 35 "Removing the Max MotionClip Manager controller..."
						removeWholeControllers result skip globalTracks

						index = 1
						while keepGoing and index <= hits.count do
						(
							anim = hits[index][1]
							-- a controller deleted in step (a) may already be gone: then
							-- getHandleByAnim throws, handle is undefined and we skip it
							handle = try ((getHandleByAnim anim) as integer) catch (undefined)
							if handle != undefined and not (hasDictValue skip handle) do
								keepGoing = removeNoteTracksOn anim hits[index][2] result progressFn (40 + 45 * index / hits.count)
							if keepGoing do
								keepGoing = reportProgress progressFn (40 + 45 * index / hits.count) \
									("Cleaned track " + (index as string) + " of " + (hits.count as string))
							index += 1
						)
						if not keepGoing do append result.errors "Stopped during deleting; some note tracks remain."
					)
					logLine ("clean: deleted " + (result.deleted as string) + " note track(s)")
					-- free the deleted tracks for real; this also clears the undo stack
					reportProgress progressFn 88 "Freeing memory (gc, clears undo)..."
					hits = #()
					gc()
					-- the scene really changed: make sure Max asks to save it
					if result.deleted > 0 do try (setSaveRequired true) catch ()
				)

				-- 4. measure what is left (deep, no time limit)
				if result.found == 0 then
				(
					result.left = 0
					lastWhere = #()
				)
				else
				(
					reportProgress progressFn 90 "Checking what is left..."
					seen = Dictionary #integer
					verifyHits = #()
					globalTracks = readGlobalTracks()
					fastScan verifyHits seen globalTracks
					fullScan verifyHits seen globalTracks progressFn 90 99 0
					summary = summarizeHits verifyHits
					result.left = summary[1]
					lastWhere = summary[2]
				)
			)
			catch (append result.errors ("Unexpected: " + (getCurrentException())))
			result.seconds = (timeStamp() - startTime) / 1000.0
			lastCount = result.left
			lastDeep = true
			lastCapped = false
			busy = false
			logLine ("clean: done, found " + (result.found as string) + ", deleted " + (result.deleted as string) \
				+ ", left " + (result.left as string) + ", " + (result.seconds as string) + " s, " \
				+ (result.errors.count as string) + " error(s)")
			reportProgress progressFn 100 "Done."
		)
		result
	),


	-- =========================================================================
	-- 3e  LIGHT, EVENTS, POPUP, INSTALL
	-- =========================================================================

	-- refreshLight: asks the Python status light to redraw from lastCount etc.
	-- v1_notetracker_refresh is defined by V1_NoteTracker.py in Python's main
	-- namespace. Never throws, even if Python or the light is missing.
	-- Takes: nothing. Returns: ok.
	fn refreshLight =
	(
		if not (isQuiet()) do try (python.Execute "v1_notetracker_refresh()") catch ()
		ok
	),

	-- checkNow: runs a check and refreshes the light. Called by the light
	-- when it is clicked and by the "Check Notes" button.
	-- Takes: deep (true = deep walk, limited to deepCheckMaxSeconds).
	-- Returns: the note track count (-1 = unknown or error).
	fn checkNow deep =
	(
		try (detect full:(deep == true) maxSeconds:settings.deepCheckMaxSeconds)
		catch (logError ("check failed: " + (getCurrentException())))
		refreshLight()
		lastCount
	),

	-- onSceneEvent: called by the event callbacks (registerCallbacks).
	-- Takes: eventKind = #open, #merge, #reset or #save. Returns: ok.
	-- #save comes from #filePostSaveProcess: notificationParam() element 1 is
	-- 1 normal save, 2 Hold, 3 Autobackup. Only 3 is acted on, and only with
	-- the read-only check.
	fn onSceneEvent eventKind =
	(
		local param, runIt, deepWanted
		runIt = true
		deepWanted = false
		case eventKind of
		(
			#open:  deepWanted = settings.deepCheckOnLoad
			#merge: deepWanted = settings.deepCheckOnLoad
			#reset: deepWanted = false
			#save:
			(
				param = try (callbacks.notificationParam()) catch (undefined)
				runIt = (classOf param == Array) and param.count >= 1 and param[1] == 3
				deepWanted = settings.deepCheckOnAutobackup
			)
		)
		if runIt do
		(
			try (detect full:deepWanted maxSeconds:settings.deepCheckMaxSeconds)
			catch (logError ("check after " + (eventKind as string) + " failed: " + (getCurrentException())))
			refreshLight()
		)
		ok
	),

	-- openCleanDialog: opens the clean popup (Section 4). Opening it twice
	-- closes the old window first. Called by the light's button and the
	-- "Note Tracks" toolbar button. Takes: nothing. Returns: ok.
	-- The popup is MODAL: while it is open the user cannot edit, open, merge
	-- or reset the scene, so nothing can change the scene under a running
	-- clean. A modal dialog still runs its own window messages, so the
	-- popup's start-up timer still fires.
	fn openCleanDialog =
	(
		if isQuiet() then logLine "quiet mode, popup not opened"
		else
		(
			try (destroyDialog V1NoteTrackerRollout) catch ()
			try (createDialog V1NoteTrackerRollout 480 470 modal:true)
			catch (logError ("popup could not open: " + (getCurrentException())))
		)
		ok
	),

	-- registerCallbacks: hooks the checks to Max events.
	-- All use one id, and that id is removed first, so running this file
	-- again never registers them twice.
	-- Every one says persistent:false: persistent callbacks are saved INSIDE
	-- the .max file, and this tool must store nothing in scenes.
	-- No pre-save event is used: nothing runs before or during a save.
	-- Takes: nothing. Returns: ok.
	fn registerCallbacks =
	(
		callbacks.removeScripts id:#V1NoteTracker
		-- latest hook after a scene has finished opening (Max 2018+)
		callbacks.addScript #filePostOpenProcessFinalized "gV1NoteTrack.onSceneEvent #open" id:#V1NoteTracker persistent:false
		callbacks.addScript #systemPostNew "gV1NoteTrack.onSceneEvent #reset" id:#V1NoteTracker persistent:false
		callbacks.addScript #systemPostReset "gV1NoteTrack.onSceneEvent #reset" id:#V1NoteTracker persistent:false
		-- autobackup has no event of its own; it is a save of type 3 here
		callbacks.addScript #filePostSaveProcess "gV1NoteTrack.onSceneEvent #save" id:#V1NoteTracker persistent:false
		if settings.checkOnMerge do
			callbacks.addScript #filePostMerge "gV1NoteTrack.onSceneEvent #merge" id:#V1NoteTracker persistent:false
		logLine "events registered"
		ok
	),

	-- installOneFile: copies one file into a folder without ever losing the
	-- working copy: copy to <target>.new first, and only when that worked
	-- delete the old target and rename .new into place. (copyFile does not
	-- overwrite, so the old file has to go before the rename.) A leftover
	-- .new file is harmless: Max only runs files ending in .ms at start up.
	-- Takes: sourcePath, targetPath. Returns: true if the new file is in place.
	fn installOneFile sourcePath targetPath =
	(
		local tempPath, placed
		placed = false
		tempPath = targetPath + ".new"
		if not (doesFileExist sourcePath) then logError ("install: missing " + sourcePath)
		else
		(
			if doesFileExist tempPath do deleteFile tempPath
			if not (copyFile sourcePath tempPath) then logError ("install: could not copy " + sourcePath + " to " + tempPath)
			else
			(
				if doesFileExist targetPath do deleteFile targetPath
				placed = renameFile tempPath targetPath
				if placed then logLine ("installed " + targetPath)
				else logError ("install: could not rename " + tempPath + " to " + targetPath + " (the new copy is left as .new)")
			)
		)
		placed
	),

	-- installToStartup: makes the tool load at every Max start.
	-- How: when this file runs from anywhere other than the user startup
	-- scripts folder (for example from the temp folder the mzp unpacks to),
	-- it copies V1_NoteTracker.ms and V1_NoteTracker.py from its own folder
	-- into getDir #userStartupScripts (see installOneFile). Max runs every .ms
	-- in that folder at start up, so from then on the tool loads itself.
	-- Folders are compared ignoring case and trailing slashes, so running
	-- from the startup folder itself never copies a file onto itself.
	-- On any failure it prints an ERROR line and the tool keeps running from
	-- where it is.
	-- Takes: nothing (uses sourceFile, set in Section 6).
	-- Returns: the folder the light should start from: the startup folder
	--          only if EVERY file copied, else this file's own folder;
	--          undefined if this file's location is unknown.
	fn installToStartup =
	(
		local sourceFolder, startupFolder, fileNames, index, allCopied, lightFolder
		lightFolder = undefined
		if sourceFile == undefined or sourceFile == "" then
			logError "cannot tell which file is running (was it run unsaved from the editor?); not installed"
		else
		(
			sourceFolder = withSlash (getFilenamePath sourceFile)
			lightFolder = sourceFolder
			startupFolder = withSlash (getDir #userStartupScripts)
			if sameFolder sourceFolder startupFolder then logLine ("running from the startup folder " + startupFolder)
			else
			(
				allCopied = true
				fileNames = #("V1_NoteTracker.ms", "V1_NoteTracker.py")
				try (makeDir startupFolder all:true) catch ()
				for index = 1 to fileNames.count do
					if not (installOneFile (sourceFolder + fileNames[index]) (startupFolder + fileNames[index])) do allCopied = false
				if allCopied then lightFolder = startupFolder
				else logError ("install incomplete; running from " + sourceFolder + " this time")
			)
		)
		lightFolder
	),

	-- startLight: runs V1_NoteTracker.py from the given folder to show the
	-- status light. The tool works without it. Skipped in quiet mode.
	-- Takes: folder (with trailing backslash, or undefined). Returns: ok.
	fn startLight folder =
	(
		local pyPath
		if isQuiet() then logLine "quiet mode, status light not started"
		else if folder == undefined then
			format "NoteTracker: status light could not start: this file's folder is unknown\n"
		else
		(
			pyPath = folder + "V1_NoteTracker.py"
			if not (doesFileExist pyPath) then
				format "NoteTracker: status light could not start: % not found\n" pyPath
			else
				try (python.ExecuteFile pyPath; logLine ("status light started from " + pyPath))
				catch (format "NoteTracker: status light could not start: %\n" (getCurrentException()))
		)
		ok
	)
)


/*==============================================================================
	SECTION 4  -  CLEAN POPUP
	Pure MAXScript, so it works even if the Python light fails.
	Opens (modal) -> runs a deep check with no time limit (progress bar
	moves) -> shows what was found -> Clean removes it and shows the result.
==============================================================================*/
rollout V1NoteTrackerRollout "Note Tracker" width:480 height:470
(
	local backupPathShown = ""   -- backup path shown in the popup, and used by Clean

	label lblFound "Found: checking..." align:#left width:450
	checkbox chkBackup "Save a backup first" checked:true
	label lblBackupPath "" align:#left width:450
	label lblWarning "Cannot be undone. Removes EVERY note track in the scene." align:#left width:450
	button btnClean "Clean" width:140 across:3
	button btnRecheck "Recheck" width:140
	button btnClose "Close" width:140
	progressBar pbProgress value:0 width:450
	label lblSummary "" align:#left width:450
	-- multi-line read-only log; a .NET TextBox scrolls and copies better than edittext
	dotNetControl txtLog "System.Windows.Forms.TextBox" width:450 height:270
	-- starts the first check a moment after opening, so the window is drawn first
	timer tmrStart interval:150 active:true

	-- addLog: adds one line to the log box. Takes: text. Returns: ok.
	fn addLog text =
	(
		txtLog.AppendText (text + "\r\n")
		ok
	)

	-- showProgress: the progressFn handed to detect and clean. Moves the bar,
	-- logs the message and lets the window repaint during long work.
	-- Takes: pct (0..100), msg. Returns: true (= keep going).
	fn showProgress pct msg =
	(
		pbProgress.value = amax 0 (amin 100 pct)
		if msg != undefined and msg != "" do addLog msg
		-- lets Windows repaint the popup while the script is busy
		windows.processPostedMessages()
		true
	)

	-- setButtons: enables or disables the buttons while work runs.
	-- Clean stays disabled when nothing was found. Takes: true/false. Returns: ok.
	fn setButtons enabledNow =
	(
		btnClean.enabled = enabledNow and gV1NoteTrack.lastCount > 0
		btnRecheck.enabled = enabledNow
		btnClose.enabled = enabledNow
		ok
	)

	-- showBackupPath: works out the backup path and shows it. Returns: ok.
	fn showBackupPath =
	(
		backupPathShown = gV1NoteTrack.backupPathFor()
		lblBackupPath.text = "Backup: " + backupPathShown
		ok
	)

	-- showFindings: shows the last check's count and where-list. Returns: ok.
	fn showFindings =
	(
		local index
		if gV1NoteTrack.lastCount < 0 then lblFound.text = "Found: unknown (see log)"
		else lblFound.text = "Found: " + (gV1NoteTrack.lastCount as string) + " note track(s)" \
			+ (if gV1NoteTrack.lastCapped then " (partial)" else "")
		for index = 1 to gV1NoteTrack.lastWhere.count do addLog ("  " + gV1NoteTrack.lastWhere[index])
		ok
	)

	-- runRecheck: deep check with no time limit, then show it. Returns: ok.
	fn runRecheck =
	(
		setButtons false
		txtLog.Clear()
		lblSummary.text = ""
		lblFound.text = "Found: checking..."
		addLog "Deep check of the whole scene (no time limit)..."
		try
		(
			gV1NoteTrack.detect full:true progressFn:showProgress maxSeconds:0
			showFindings()
		)
		catch (addLog ("ERROR: " + (getCurrentException())))
		gV1NoteTrack.refreshLight()
		setButtons true
		ok
	)

	-- runClean: runs the clean, then shows found / deleted / left / seconds /
	-- backup / errors and a one-line verdict. Returns: ok.
	fn runClean =
	(
		local backupPath, result, index, verdict
		setButtons false
		lblSummary.text = "Cleaning..."
		backupPath = if chkBackup.checked then backupPathShown else undefined
		addLog "---- Clean started ----"
		try
		(
			result = gV1NoteTrack.clean backupPath:backupPath progressFn:showProgress
			addLog ("Found:   " + (result.found as string))
			addLog ("Deleted: " + (result.deleted as string))
			addLog ("Left:    " + (result.left as string))
			addLog ("Seconds: " + (result.seconds as string))
			addLog ("Backup:  " + (if backupPath != undefined then backupPath else "none (checkbox was off)"))
			for index = 1 to result.errors.count do addLog ("ERROR: " + result.errors[index])
			verdict = if result.left == 0 and result.errors.count == 0 then "RESULT: CLEAN"
				else if result.left == 0 then "RESULT: CLEAN, with " + (result.errors.count as string) + " error(s), see log"
				else if result.deleted > 0 then "RESULT: " + (result.left as string) + " LEFT, see log"
				else "RESULT: FAILED, see log"
			verdict += "  (found " + (result.found as string) + ", deleted " + (result.deleted as string) \
				+ ", " + (result.seconds as string) + " s)"
			lblSummary.text = verdict
			addLog verdict
			lblFound.text = "Found now: " + (gV1NoteTrack.lastCount as string) + " note track(s)"
			if result.deleted > 0 do addLog "Save the scene (File > Save As compacts it best) to keep the result."
		)
		catch
		(
			addLog ("ERROR: " + (getCurrentException()))
			lblSummary.text = "RESULT: FAILED, see log"
		)
		gV1NoteTrack.refreshLight()
		showBackupPath()   -- new time stamp for a possible next backup
		setButtons true
		ok
	)

	on V1NoteTrackerRollout open do
	(
		-- own try: if setting the title fails, the rest of the setup still runs
		try (V1NoteTrackerRollout.title = "Note Tracker v" + gV1NoteTrack.toolVersion)
		catch (format "NoteTracker: ERROR: popup title: %\n" (getCurrentException()))
		try
		(
			txtLog.Multiline = true
			txtLog.ReadOnly = true
			txtLog.ScrollBars = (dotNetClass "System.Windows.Forms.ScrollBars").Vertical
			chkBackup.checked = gV1NoteTrack.settings.backupBeforeClean
			showBackupPath()
			setButtons false
		)
		catch (addLog ("ERROR: " + (getCurrentException())))
	)

	on tmrStart tick do
	(
		tmrStart.active = false   -- run once only
		runRecheck()
	)

	on btnClean pressed do runClean()
	on btnRecheck pressed do runRecheck()
	on btnClose pressed do destroyDialog V1NoteTrackerRollout
)


/*==============================================================================
	SECTION 5  -  TOOLBAR BUTTONS
	Customize > Customize User Interface > Toolbars, category "V1_Scripts".
	Max caches macroScripts and may load them before this file has created
	gV1NoteTrack, so they look the global up by name and tell the user to
	reinstall if it is missing.
==============================================================================*/
macroScript V1_NoteTracker_Clean
	category:"V1_Scripts"
	buttonText:"Note Tracks"
	tooltip:"Note Tracker - clean note tracks"
(
	on execute do
	(
		-- "tool" is a MAXScript reserved word, hence the name noteTool
		local noteTool = if globalVars.isGlobal #gV1NoteTrack then globalVars.get #gV1NoteTrack else undefined
		if noteTool == undefined then messageBox "Note Tracker is not loaded. Reinstall it by dragging V1_Scripts_NoteTracker.mzp onto a viewport." title:"Note Tracker"
		else noteTool.openCleanDialog()
	)
)

macroScript V1_NoteTracker_Check
	category:"V1_Scripts"
	buttonText:"Check Notes"
	tooltip:"Note Tracker - check the scene now"
(
	on execute do
	(
		local noteTool = if globalVars.isGlobal #gV1NoteTrack then globalVars.get #gV1NoteTrack else undefined
		if noteTool == undefined then messageBox "Note Tracker is not loaded. Reinstall it by dragging V1_Scripts_NoteTracker.mzp onto a viewport." title:"Note Tracker"
		else noteTool.checkNow true
	)
)


/*==============================================================================
	SECTION 6  -  START UP
	Runs every time this file runs: at Max start (from the startup folder)
	or when it is installed / run by hand.
==============================================================================*/
(
	local lightFolder
	gV1NoteTrack = V1NoteTrackCore settings:(V1NoteTrackerSettings())
	gV1NoteTrack.toolVersion = gV1NoteTrack.settings.toolVersion
	-- getSourceFileName() only knows the running file while it is loading,
	-- so it is read here, not later inside a function
	gV1NoteTrack.sourceFile = getSourceFileName()
	gV1NoteTrack.logLine ("version " + gV1NoteTrack.toolVersion + " loading from " + (gV1NoteTrack.sourceFile as string))

	gV1NoteTrack.registerCallbacks()
	lightFolder = gV1NoteTrack.installToStartup()

	-- one check now, so the light has something to show straight away
	gV1NoteTrack.detect full:gV1NoteTrack.settings.deepCheckOnLoad maxSeconds:gV1NoteTrack.settings.deepCheckMaxSeconds

	gV1NoteTrack.startLight lightFolder
	gV1NoteTrack.refreshLight()
	ok
)
