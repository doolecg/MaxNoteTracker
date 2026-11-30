# Builds dist\V1_Scripts_NoteTracker.mzp.
# Drop that file on a 3ds Max viewport to install Note Tracker.
#
# An .mzp is a plain zip with a different file ending. Inside it:
#   mzp.run            - tells Max what to do with the package (see install\mzp.run)
#   V1_NoteTracker.ms  - the tool; when run it copies itself into Max's user startup folder
#   V1_NoteTracker.py  - the status light, started by the .ms
#
# Run from anywhere:  powershell -File tools\build-mzp.ps1

$root = Split-Path $PSScriptRoot -Parent          # the MaxNoteTracker folder
$out  = Join-Path $root "dist"                    # where the finished package goes
$zip  = Join-Path $out "V1_Scripts_NoteTracker.zip"
$mzp  = Join-Path $out "V1_Scripts_NoteTracker.mzp"

# The files that go into the package. Add a line here if the tool gains a file.
$files = @(
    (Join-Path $root "install\mzp.run"),
    (Join-Path $root "V1_NoteTracker.ms"),
    (Join-Path $root "V1_NoteTracker.py")
)

# Stop early with a clear message if a file is missing, instead of building a broken package.
foreach ($file in $files) {
    if (-not (Test-Path $file)) { throw "Missing file, package not built: $file" }
}

New-Item -ItemType Directory $out -Force | Out-Null
Remove-Item $zip, $mzp -ErrorAction SilentlyContinue      # clear the last build
Compress-Archive -Path $files -DestinationPath $zip       # Compress-Archive only writes .zip ...
Move-Item $zip $mzp -Force                                # ... so move it to the .mzp name afterwards (-Force replaces a leftover .mzp)
$mzp                                                      # print the path of the finished package
