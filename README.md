# Note Tracker

A status light for 3ds Max 2026 that tells you when a scene has note tracks, and a button to clean them out.

Note tracks pile up in some scenes (mostly under the Track View global track "Max MotionClip Manager") and make files big and slow. Note Tracker shows a red dot when the scene has any, and a green dot when it is clean.

> **Status:** version 1.0. The code has been reviewed but has not yet been run inside 3ds Max. Test it on a copy of a scene first.

## What you see

A small bar docked at the bottom of the Max window:

`[button]  Note Tracks:  ●  [count]`

| Dot | Meaning |
|---|---|
| Red | The scene has note tracks. The count shows how many. |
| Green | No note tracks found. |
| Grey | Not checked yet, or the check could not finish. Hover for the reason. |

- **Click the button or the count** to open the clean popup.
- **Click the dot or the label** to run a full check of the whole scene.
- **Hover** to see where the note tracks are.

## Install

1. Drag `dist\V1_Scripts_NoteTracker.mzp` onto a 3ds Max viewport.
2. That is all. The tool copies itself into your user startup scripts folder, so it loads every time Max starts. It also starts working straight away.

Two buttons are added under **Customize > Customize User Interface**, category **V1_Scripts**:

- **Note Tracks**: opens the clean popup.
- **Check Notes**: checks the scene now.

To update, drag a newer `.mzp` onto a viewport. It replaces the old copy.

## Uninstall

Delete these two files, then restart Max:

- `V1_NoteTracker.ms`
- `V1_NoteTracker.py`

They are in your user startup scripts folder. To find it, type this in the MAXScript Listener:

```
getDir #userStartupScripts
```

## When it checks

- When a scene is opened, and after New, Reset and Merge.
- After every autobackup.
- When you click the dot.

By default these automatic checks are the **fast check**: it looks at the Track View global tracks, which is where the problem normally lives. Note tracks sitting on objects, modifiers or materials are only found by the **full check** (click the dot, or open the clean popup). You can change this in the settings.

## Cleaning

The clean popup shows how many note tracks were found and where, then:

1. Saves a backup next to your scene, named `<scene>_preNoteTracks_<date_time>.max` (on by default).
2. Deletes the whole "Max MotionClip Manager" controller.
3. Removes every other note track in the scene.
4. Frees memory and checks again, so the "left" number is measured.

Things to know before you press Clean:

- **It cannot be undone.** Freeing memory clears Max's undo list. The backup is your way back.
- **It removes every note track**, including any that someone added on purpose.
- If the backup fails, nothing is deleted.

## Scene safety

- Checking only reads the scene. It adds nothing and changes nothing: no note tracks, no scale or units, no transforms, no selection, no time changes.
- Nothing from this tool is saved inside your `.max` files.
- Only the Clean button changes a scene, and it only removes note tracks.

## Settings

Every value you may want to change is at the top of each file, with a comment explaining it.

In `V1_NoteTracker.ms`:

| Setting | Default | What it does |
|---|---|---|
| `deepCheckOnLoad` | `false` | Run the full check when a scene opens. |
| `deepCheckOnAutobackup` | `false` | Run the full check after each autobackup. |
| `deepCheckMaxSeconds` | `3.0` | An automatic full check stops after this long, so loading never hangs. |
| `backupBeforeClean` | `true` | Whether the popup's backup box starts ticked. |
| `backupSuffix` | `"_preNoteTracks_"` | Text added to the backup file name. |
| `wholeControllerNames` | `#("Max_MotionClip_Manager")` | Global tracks whose whole controller is deleted. Do not add the Anim Layer Control Manager here. |
| `checkOnMerge` | `true` | Check again after a merge. |
| `printToListener` | `true` | Print a line to the Listener for each check and clean step. |

In `V1_NoteTracker.py`: the label text, dot and count colours, sizes, and whether the bar docks at the bottom or top.

After changing a setting, rebuild the package and drag it into Max again, or edit the installed copy in your startup scripts folder and restart Max.

## Files

| File | What it is |
|---|---|
| `V1_NoteTracker.ms` | The tool: settings, check, clean, popup, install. |
| `V1_NoteTracker.py` | The status light. Started by the `.ms`; does nothing on its own. |
| `install\mzp.run` | Tells Max what to do with the package. |
| `tools\build-mzp.ps1` | Builds the package. |
| `dist\V1_Scripts_NoteTracker.mzp` | The built package you drag into Max. |

## Rebuild the package

```powershell
powershell -File tools\build-mzp.ps1
```

When you change the version, change it in both `V1_NoteTracker.ms` (`toolVersion`) and `install\mzp.run`. Keep the `mzp.run` version a plain number such as `1.1`.

## If something looks wrong

Open the MAXScript Listener (F11) and look for lines starting with `NoteTracker:`. To check by hand, type:

```
gV1NoteTrack.checkNow true
gV1NoteTrack.lastCount
gV1NoteTrack.lastWhere
gV1NoteTrack.lastGlobalRoute
```

`lastGlobalRoute` should say `"index"` or `"property"`. If it says `"none"`, the tool could not read the Track View global tracks and the light will stay grey.

## Known limits

- The light is a small docked bar at the bottom of the window. It is not inside Max's own status bar, because Max gives scripts no supported way in.
- Needs 3ds Max 2026 (it uses the PySide6 that ships with Max). The clean popup and the two buttons still work if the light cannot start.
