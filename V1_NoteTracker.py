"""
V1_NoteTracker.py - the Note Tracker status light for 3ds Max 2026.

WHAT THIS FILE IS
    A small status light that looks like 3ds Max's own "Safe Scene Script
    Execution" indicator in the bottom status bar:

        [small button]  Note Tracks:  (dot)  (pill with a number)

    The dot is red when the scene has note tracks, green when the scene is
    clean and grey when the state is unknown. The pill shows how many note
    tracks were found.

HOW IT IS STARTED
    This file is started by V1_NoteTracker.ms with python.ExecuteFile.
    On its own it does nothing useful: all the real work (finding and cleaning
    note tracks) is done by the MAXScript side, which keeps its results in the
    MAXScript global gV1NoteTrack. This file only reads those results and
    draws them.

WHAT THE MAXSCRIPT SIDE CALLS
    v1_notetracker_refresh()   re-reads gV1NoteTrack and repaints the light.
                               Called after every check and every clean.
    v1_notetracker_build()     builds (or rebuilds) the light.
    v1_notetracker_remove()    takes the light away.

MAP OF THE SECTIONS
    1. SETTINGS              every value you may want to change
    2. IMPORTS               Python, Qt and 3ds Max modules
    3. KEPT REFERENCES       module-level references that keep the light alive
    4. READING THE TRACKER   safe reads of gV1NoteTrack and safe calls into it
    5. TEXT HELPERS          the pill text and the tooltip text
    6. SMALL PAINTED PARTS   the button icon, the dot, the pill, the label
    7. THE LIGHT WIDGET      puts the parts together in one row
    8. HOSTING               the toolbar, and the optional spot next to Max's light
    9. PUBLIC FUNCTIONS      build, refresh, remove (the names MAXScript uses)
   10. START                 what happens when the .ms runs this file
"""


# =============================================================================
# 1. SETTINGS
#    Change values here. Nothing tunable is hidden further down the file.
#    Colours are "#RRGGBB" text, the same as in a web page or Photoshop.
# =============================================================================

# --- Words shown on screen ---------------------------------------------------
LABEL_TEXT = "Note Tracks:"         # Text beside the dot. Any short text.
TOOL_NAME = "Note Tracker"          # Name used in the tooltip and printed messages.
TOOLBAR_TITLE = "Note Tracker"      # Name of the toolbar in Max's right-click toolbar list.

# --- Dot colours -------------------------------------------------------------
DOT_COLOR_FOUND = "#e04848"         # Dot colour when the scene has note tracks (red).
DOT_COLOR_CLEAN = "#4cc055"         # Dot colour when the scene is clean (green).
DOT_COLOR_UNKNOWN = "#8a8a8a"       # Dot colour when not checked yet or on error (grey).

# --- Pill colours ------------------------------------------------------------
PILL_BACKGROUND_COLOR = "#2b2b2b"   # Fill of the rounded pill behind the number (dark).
PILL_TEXT_COLOR = "#ffffff"         # Colour of the number inside the pill (white).

# --- Icon on the small button ------------------------------------------------
ICON_COLOR = ""                     # Colour of the drawn flag icon. "" = follow Max's theme text colour.

# --- Sizes, in logical pixels (Qt scales them for high-DPI screens) ----------
LIGHT_HEIGHT = 20                   # Height of the whole light. 18 to 24 fits a Max status row.
BUTTON_SIZE = 18                    # Width and height of the small button. Keep <= LIGHT_HEIGHT.
ICON_SIZE = 14                      # Size of the drawn icon inside the button. Keep < BUTTON_SIZE.
DOT_DIAMETER = 10                   # Diameter of the round dot. 8 to 12 looks right.
PILL_HEIGHT = 14                    # Height of the pill. Keep < LIGHT_HEIGHT.
PILL_SIDE_PADDING = 5               # Empty space left and right of the number in the pill.
PILL_FONT_PIXEL_SIZE = 10           # Size of the number in the pill, in pixels.
PART_SPACING = 4                    # Gap between button, label, dot and pill.

# --- Count text in the pill --------------------------------------------------
COUNT_EXACT_LIMIT = 999             # Counts up to this are shown in full, e.g. "742".
COUNT_CAP_LIMIT = 100000            # Counts from this up show COUNT_CAP_TEXT. Between: "12k".
COUNT_CAP_TEXT = "99k+"             # Text shown for very large counts. Keep it short.
UNKNOWN_COUNT_TEXT = "?"            # Text shown in the pill when the count is unknown.

# --- Tooltip -----------------------------------------------------------------
TOOLTIP_WHERE_LINE_LIMIT = 11       # Most "where" lines listed in the tooltip. Any whole number >= 0.
                                    # Keep it one more than whereListLength in V1_NoteTracker.ms
                                    # (the .ms adds one "... and N more tracks" line after its list).

# --- Where the light goes ----------------------------------------------------
TOOLBAR_AREA = "bottom"             # Which edge of Max the toolbar sits on: "bottom" or "top".
TOOLBAR_MOVABLE = True              # True = you can drag the toolbar by its handle. False = fixed.

# Experimental: put the light right after Max's own "Safe Scene Script
# Execution" indicator instead of in its own toolbar.
# This uses an UNDOCUMENTED route, was NOT tested, and may break in any Max
# update. If anything is not as expected the light falls back to the toolbar.
PLACE_NEXT_TO_SECURITY_LIGHT = False        # True or False. Default False.
SECURITY_LIGHT_TOOLTIP_TEXT = "Safe Scene Script"  # Words searched for in the tooltip of Max's indicator.

# --- Start-up ----------------------------------------------------------------
STARTUP_RETRY_COUNT = 10            # How many times to look for Max's main window before giving up.
STARTUP_RETRY_DELAY_MS = 500        # Wait between those tries, in milliseconds.

# --- Names used to find our own pieces again (change only if they clash) -----
TOOLBAR_OBJECT_NAME = "V1NoteTrackerToolBar"   # Qt objectName of our toolbar.
LIGHT_OBJECT_NAME = "V1NoteTrackerLight"       # Qt objectName of the light widget itself.
TRACKER_GLOBAL_NAME = "gV1NoteTrack"           # MAXScript global written by V1_NoteTracker.ms.


# =============================================================================
# 2. IMPORTS
#    Each import is guarded so that a missing module prints one line instead
#    of throwing an error into the MAXScript that started this file.
# =============================================================================

import builtins  # Used at the end to make the public functions findable from anywhere.

IMPORTS_OK = True        # Becomes False if Qt or the Max modules cannot be loaded.
IMPORT_PROBLEM = ""      # Short reason, printed once, when IMPORTS_OK is False.

try:
    # Max 2026 ships PySide6 (Qt 6). Max already runs its own QApplication,
    # so this file NEVER creates one: a second QApplication would crash Max.
    from PySide6 import QtCore, QtGui, QtWidgets
    import pymxs   # Bridge to MAXScript: pymxs.runtime.<name> reads MAXScript globals.
    import qtmax   # Autodesk's helper that hands us Max's main Qt window.
except Exception as import_error:  # Catch everything: a broken light must never break Max.
    IMPORTS_OK = False
    IMPORT_PROBLEM = str(import_error)


def print_message(text):
    """Print one line to the MAXScript Listener, prefixed so it is easy to spot."""
    try:
        print("NoteTracker: " + text)
    except Exception:
        pass  # Printing itself should never be the thing that fails.


# =============================================================================
# 3. KEPT REFERENCES
#    Python deletes objects nobody points to. Qt widgets parented to Max's main
#    window are kept alive by Qt, but we also keep our own references here so
#    refresh() can find the light quickly and nothing is collected by surprise.
# =============================================================================

kept_toolbar = None   # The QToolBar holding the light, when the toolbar route is used.
kept_light = None     # The NoteTrackerLight widget, whichever route is used.


# =============================================================================
# 4. READING THE TRACKER
#    Everything that touches MAXScript lives here, and every call is wrapped in
#    try/except. Errors become a "problem" text shown in the tooltip.
# =============================================================================

class TrackerState:
    """Plain holder for what the light needs to show, read from gV1NoteTrack.

    count       note tracks found by the last check; -1 = unknown or error
    where_lines short texts saying where the note tracks are
    was_deep    True when the last check walked the whole scene
    was_capped  True when the last check stopped at its time limit
    version     tool version text, "" when unknown
    problem     "" when all reads worked, otherwise a short reason
    """

    def __init__(self):
        self.count = -1
        self.where_lines = []
        self.was_deep = False
        self.was_capped = False
        self.version = ""
        self.problem = ""


def get_tracker():
    """Return the MAXScript global gV1NoteTrack, or None if it does not exist.

    pymxs may return None for an undefined global, or may raise; both are
    handled here so callers only need to check for None.
    """
    try:
        return getattr(pymxs.runtime, TRACKER_GLOBAL_NAME, None)
    except Exception:
        return None


def maxscript_array_to_list(maxscript_array):
    """Turn a MAXScript array (or None) into a Python list of strings."""
    if maxscript_array is None:
        return []
    try:
        return [str(item) for item in maxscript_array]  # pymxs arrays can be looped over.
    except Exception:
        return []


def read_tracker_state():
    """Read every value the light needs from gV1NoteTrack. Never raises."""
    state = TrackerState()

    tracker = get_tracker()
    if tracker is None:
        state.problem = TRACKER_GLOBAL_NAME + " not found - V1_NoteTracker.ms has not run yet"
        return state

    try:
        count_value = tracker.lastCount
        state.count = int(count_value) if count_value is not None else -1
        state.where_lines = maxscript_array_to_list(tracker.lastWhere)
        state.was_deep = bool(tracker.lastDeep)
        state.was_capped = bool(tracker.lastCapped)
        version_value = tracker.toolVersion
        state.version = str(version_value) if version_value is not None else ""
    except Exception as read_error:
        # One property was missing or the wrong type: show grey with the reason.
        state.count = -1
        state.problem = "could not read " + TRACKER_GLOBAL_NAME + ": " + str(read_error)
        print_message(state.problem)

    return state


def maxscript_call_text(method_name, arguments):
    """Return the MAXScript text for gV1NoteTrack.<method_name> with the given arguments.

    Examples: ("checkNow", (True,)) -> "gV1NoteTrack.checkNow true"
              ("openCleanDialog", ()) -> "gV1NoteTrack.openCleanDialog()"
    Only True/False and plain numbers are ever passed, so nothing needs quoting.
    """
    if not arguments:
        return TRACKER_GLOBAL_NAME + "." + method_name + "()"
    parts = []
    for argument in arguments:
        if argument is True:
            parts.append("true")
        elif argument is False:
            parts.append("false")
        else:
            parts.append(str(argument))
    return TRACKER_GLOBAL_NAME + "." + method_name + " " + " ".join(parts)


def call_tracker_now(method_name, arguments):
    """Call gV1NoteTrack.<method_name>(*arguments) right now. Never raises.

    Two routes, because calling a MAXScript struct member function through
    pymxs could not be tested here:
      1. direct:  pymxs.runtime.gV1NoteTrack.<method_name>(*arguments)
      2. by text: pymxs.runtime.execute("gV1NoteTrack.<method_name> ...")
    The second is only tried when the first raises. One line is printed only
    if both fail.
    """
    direct_problem = ""
    tracker = get_tracker()
    if tracker is None:
        direct_problem = TRACKER_GLOBAL_NAME + " not found"
    else:
        try:
            method = getattr(tracker, method_name)
            method(*arguments)
            return
        except Exception as call_error:
            direct_problem = str(call_error)

    call_text = maxscript_call_text(method_name, arguments)
    try:
        pymxs.runtime.execute(call_text)
    except Exception as execute_error:
        print_message(method_name + " failed (direct: " + direct_problem
                      + "; execute " + call_text + ": " + str(execute_error) + ")")
        refresh_light_safely()  # The MAXScript side may not have refreshed us.


def call_tracker_later(method_name, *arguments):
    """Run call_tracker_now on the next turn of Qt's event loop.

    Why later and not straight away: the mouse click that asks for this is
    still being handled by Qt. A deep check or a MAXScript dialog can take a
    while and calls back into refresh(), so we let the click finish first.
    """
    QtCore.QTimer.singleShot(0, lambda: call_tracker_now(method_name, arguments))


# =============================================================================
# 5. TEXT HELPERS
# =============================================================================

def format_count_text(count):
    """Return the short text for the pill, e.g. "0", "742", "12k", "99k+" or "?"."""
    if count < 0:
        return UNKNOWN_COUNT_TEXT
    if count <= COUNT_EXACT_LIMIT:
        return str(count)
    if count < COUNT_CAP_LIMIT:
        return str(count // 1000) + "k"   # Whole thousands only, to keep the pill narrow.
    return COUNT_CAP_TEXT


def build_tooltip_text(state):
    """Return the multi-line tooltip text for the given TrackerState."""
    title = TOOL_NAME
    if state.version:
        title = TOOL_NAME + " v" + state.version

    lines = []

    # First line: the headline.
    if state.problem:
        lines.append(title + " - status unknown")
        lines.append(state.problem)
    elif state.count < 0 and state.where_lines:
        lines.append(title + " - status unknown")  # The where lines below say why.
    elif state.count < 0:
        lines.append(title + " - not checked yet")
    elif state.count == 0:
        lines.append(title + " - scene is clean")
    elif state.count == 1:
        lines.append(title + " - 1 note track found")
    else:
        lines.append(title + " - " + str(state.count) + " note tracks found")

    # Middle lines: where the note tracks are, and how good the last check was.
    if not state.problem and state.count >= 0:
        shown_lines = state.where_lines[:TOOLTIP_WHERE_LINE_LIMIT]
        lines.extend(shown_lines)
        hidden_count = len(state.where_lines) - len(shown_lines)
        if hidden_count > 0:
            lines.append("... and " + str(hidden_count) + " more")
        if not state.was_deep:
            lines.append("global tracks only - click the dot for a full check")
        if state.was_capped:
            lines.append("check stopped at its time limit - results may be incomplete")
    elif not state.problem:
        # Unknown count: the .ms puts the reason first in lastWhere (for example
        # "the Track View global tracks could not be read" or "the check stopped
        # at its time limit ..."), so show those lines.
        lines.extend(state.where_lines[:TOOLTIP_WHERE_LINE_LIMIT])

    # Last line: what the clicks do.
    lines.append("Click the button to clean. Click the dot to recheck.")
    return "\n".join(lines)  # Plain-text tooltips show "\n" as a new line.


def choose_dot_color(state):
    """Return the dot colour text for the given TrackerState."""
    if state.problem or state.count < 0:
        return DOT_COLOR_UNKNOWN
    if state.count == 0:
        return DOT_COLOR_CLEAN
    return DOT_COLOR_FOUND


# =============================================================================
# 6. SMALL PAINTED PARTS
#    Everything is drawn in code with QPainter. No image files: the tool ships
#    as two text files only. Sizes are logical pixels, so Qt 6 scales them on
#    high-DPI screens by itself.
# =============================================================================

def draw_flag_icon(color, device_pixel_ratio):
    """Return a QIcon of a small flag (a pole with a pennant), drawn in code.

    device_pixel_ratio is the screen scale (1.0, 1.5, 2.0 ...). The pixmap is
    made that much bigger and told its ratio, so the icon stays sharp.
    """
    pixel_size = max(1, int(round(ICON_SIZE * device_pixel_ratio)))
    pixmap = QtGui.QPixmap(pixel_size, pixel_size)
    pixmap.setDevicePixelRatio(device_pixel_ratio)  # From here on we draw in logical pixels.
    pixmap.fill(QtCore.Qt.GlobalColor.transparent)

    unit = ICON_SIZE / 16.0  # The shape is designed on a 16 x 16 grid and scaled to ICON_SIZE.
    painter = QtGui.QPainter(pixmap)
    try:
        painter.setRenderHint(QtGui.QPainter.RenderHint.Antialiasing)

        # The pole: a vertical line on the left.
        pole_pen = QtGui.QPen(color, 1.5 * unit)
        pole_pen.setCapStyle(QtCore.Qt.PenCapStyle.RoundCap)
        painter.setPen(pole_pen)
        painter.drawLine(QtCore.QPointF(4 * unit, 2 * unit), QtCore.QPointF(4 * unit, 14 * unit))

        # The pennant: a filled triangle hanging from the top of the pole.
        painter.setPen(QtCore.Qt.PenStyle.NoPen)
        painter.setBrush(color)
        pennant = QtGui.QPolygonF([
            QtCore.QPointF(4.5 * unit, 2.5 * unit),
            QtCore.QPointF(13.0 * unit, 5.5 * unit),
            QtCore.QPointF(4.5 * unit, 8.5 * unit),
        ])
        painter.drawPolygon(pennant)
    finally:
        painter.end()  # Always end the painter, or Qt warns and the pixmap may stay locked.

    return QtGui.QIcon(pixmap)


if IMPORTS_OK:
    # The classes below need Qt, so they are only defined when Qt loaded.

    class ClickableLabel(QtWidgets.QLabel):
        """A QLabel that sends `clicked` when the left mouse button is released on it."""

        clicked = QtCore.Signal()

        def __init__(self, text, parent=None):
            """Make the label and give it a pointing-hand cursor as hover feedback."""
            super().__init__(text, parent)
            self.setCursor(QtCore.Qt.CursorShape.PointingHandCursor)

        def mouseReleaseEvent(self, event):
            """Send `clicked` if the left button was released inside the label."""
            if (event.button() == QtCore.Qt.MouseButton.LeftButton
                    and self.rect().contains(event.position().toPoint())):
                self.clicked.emit()
            super().mouseReleaseEvent(event)

    class ClickablePaintedPart(QtWidgets.QWidget):
        """Base for the dot and the pill: a small widget that can be clicked.

        The dot and the pill each draw themselves in their own paintEvent.
        """

        clicked = QtCore.Signal()

        def __init__(self, parent=None):
            """Make the part with a pointing-hand cursor and a fixed size."""
            super().__init__(parent)
            self.setCursor(QtCore.Qt.CursorShape.PointingHandCursor)
            self.setSizePolicy(QtWidgets.QSizePolicy.Policy.Fixed,
                               QtWidgets.QSizePolicy.Policy.Fixed)

        def mouseReleaseEvent(self, event):
            """Send `clicked` if the left button was released inside the part."""
            if (event.button() == QtCore.Qt.MouseButton.LeftButton
                    and self.rect().contains(event.position().toPoint())):
                self.clicked.emit()
            super().mouseReleaseEvent(event)

    class StatusDot(ClickablePaintedPart):
        """The small round coloured dot (red, green or grey)."""

        def __init__(self, parent=None):
            """Start grey: the state is unknown until the first refresh."""
            super().__init__(parent)
            self.dot_color = QtGui.QColor(DOT_COLOR_UNKNOWN)

        def set_color(self, color_text):
            """Change the dot colour ("#RRGGBB") and repaint."""
            self.dot_color = QtGui.QColor(color_text)
            self.update()  # Ask Qt to call paintEvent soon.

        def sizeHint(self):
            """Room for the dot plus one pixel each side for antialiasing."""
            return QtCore.QSize(DOT_DIAMETER + 2, LIGHT_HEIGHT)

        def paintEvent(self, event):
            """Draw the filled circle in the middle of the widget."""
            painter = QtGui.QPainter(self)
            try:
                painter.setRenderHint(QtGui.QPainter.RenderHint.Antialiasing)
                painter.setPen(QtCore.Qt.PenStyle.NoPen)
                painter.setBrush(self.dot_color)
                left = (self.width() - DOT_DIAMETER) / 2.0
                top = (self.height() - DOT_DIAMETER) / 2.0
                painter.drawEllipse(QtCore.QRectF(left, top, DOT_DIAMETER, DOT_DIAMETER))
            finally:
                painter.end()

    class CountPill(ClickablePaintedPart):
        """The small rounded dark pill with the count written in white."""

        def __init__(self, parent=None):
            """Start with the "unknown" text until the first refresh."""
            super().__init__(parent)
            self.count_text = UNKNOWN_COUNT_TEXT
            self.pill_font = QtGui.QFont(self.font())  # Start from the theme font...
            self.pill_font.setPixelSize(PILL_FONT_PIXEL_SIZE)  # ...at our own small size.

        def set_text(self, text):
            """Change the text, tell the layout our width may change, and repaint."""
            if text != self.count_text:
                self.count_text = text
                self.updateGeometry()  # The pill width depends on the text width.
            self.update()

        def pill_width(self):
            """Width of the pill: text width plus padding, never narrower than a circle."""
            metrics = QtGui.QFontMetricsF(self.pill_font)
            text_width = metrics.horizontalAdvance(self.count_text)
            return max(float(PILL_HEIGHT), text_width + 2 * PILL_SIDE_PADDING)

        def sizeHint(self):
            """Room for the pill plus one pixel each side for antialiasing."""
            return QtCore.QSize(int(round(self.pill_width())) + 2, LIGHT_HEIGHT)

        def paintEvent(self, event):
            """Draw the rounded pill and the centred white number on it."""
            painter = QtGui.QPainter(self)
            try:
                painter.setRenderHint(QtGui.QPainter.RenderHint.Antialiasing)
                width = self.pill_width()
                left = (self.width() - width) / 2.0
                top = (self.height() - PILL_HEIGHT) / 2.0
                pill_rect = QtCore.QRectF(left, top, width, PILL_HEIGHT)
                corner_radius = PILL_HEIGHT / 2.0  # Half the height gives fully round ends.

                painter.setPen(QtCore.Qt.PenStyle.NoPen)
                painter.setBrush(QtGui.QColor(PILL_BACKGROUND_COLOR))
                painter.drawRoundedRect(pill_rect, corner_radius, corner_radius)

                painter.setPen(QtGui.QColor(PILL_TEXT_COLOR))
                painter.setFont(self.pill_font)
                centred = QtGui.QTextOption(QtCore.Qt.AlignmentFlag.AlignCenter)
                painter.drawText(pill_rect, self.count_text, centred)
            finally:
                painter.end()

    # =========================================================================
    # 7. THE LIGHT WIDGET
    # =========================================================================

    class NoteTrackerLight(QtWidgets.QWidget):
        """The whole light in one row: [button] "Note Tracks:" (dot) (pill).

        Button or pill click -> gV1NoteTrack.openCleanDialog()
        Label or dot click   -> gV1NoteTrack.checkNow(true)   (deep recheck)
        Text and background colours come from the widget palette, so the
        light follows Max's dark or light theme on its own.
        """

        def __init__(self, parent=None):
            """Make the four parts, lay them out and connect the clicks."""
            super().__init__(parent)
            self.setObjectName(LIGHT_OBJECT_NAME)  # Lets us find and remove it again later.
            self.setFixedHeight(LIGHT_HEIGHT)

            self.clean_button = self.make_clean_button()
            self.label = ClickableLabel(LABEL_TEXT, self)
            self.label.setAlignment(QtCore.Qt.AlignmentFlag.AlignVCenter
                                    | QtCore.Qt.AlignmentFlag.AlignLeft)
            self.dot = StatusDot(self)
            self.pill = CountPill(self)

            layout = QtWidgets.QHBoxLayout(self)
            layout.setContentsMargins(2, 0, 4, 0)
            layout.setSpacing(PART_SPACING)
            layout.addWidget(self.clean_button)
            layout.addWidget(self.label)
            layout.addWidget(self.dot)
            layout.addWidget(self.pill)

            # What each click does. call_tracker_later lets the click finish first.
            self.clean_button.clicked.connect(lambda: call_tracker_later("openCleanDialog"))
            self.pill.clicked.connect(lambda: call_tracker_later("openCleanDialog"))
            self.label.clicked.connect(lambda: call_tracker_later("checkNow", True))
            self.dot.clicked.connect(lambda: call_tracker_later("checkNow", True))

        def make_clean_button(self):
            """Make the small flat button with the drawn flag icon."""
            button = QtWidgets.QToolButton(self)
            button.setAutoRaise(True)  # Flat until hovered, like Max's own status bar buttons.
            button.setFixedSize(BUTTON_SIZE, BUTTON_SIZE)
            button.setIconSize(QtCore.QSize(ICON_SIZE, ICON_SIZE))
            button.setCursor(QtCore.Qt.CursorShape.PointingHandCursor)
            if ICON_COLOR:
                icon_color = QtGui.QColor(ICON_COLOR)
            else:
                # Theme text colour, so the icon is light on dark Max and dark on light Max.
                icon_color = button.palette().color(QtGui.QPalette.ColorRole.ButtonText)
            button.setIcon(draw_flag_icon(icon_color, button.devicePixelRatioF()))
            return button

        def show_state(self, state):
            """Paint the dot, the pill and the tooltip for the given TrackerState."""
            self.dot.set_color(choose_dot_color(state))
            if state.problem:
                self.pill.set_text(UNKNOWN_COUNT_TEXT)
            else:
                self.pill.set_text(format_count_text(state.count))

            tooltip_text = build_tooltip_text(state)
            # The same tooltip on every part, so it shows wherever the mouse rests.
            for part in (self, self.clean_button, self.label, self.dot, self.pill):
                part.setToolTip(tooltip_text)


# =============================================================================
# 8. HOSTING
#    Default route: our own QToolBar on Max's main window (documented Qt use).
#    Optional route: inside the row of Max's own security indicator
#    (undocumented, untested, off by default).
# =============================================================================

def get_main_window():
    """Return Max's main Qt window, or None if it is not ready yet."""
    try:
        return qtmax.GetQMaxMainWindow()
    except Exception:
        return None


def chosen_toolbar_area():
    """Turn the TOOLBAR_AREA setting ("bottom"/"top") into Qt's toolbar area value."""
    if str(TOOLBAR_AREA).strip().lower() == "top":
        return QtCore.Qt.ToolBarArea.TopToolBarArea
    return QtCore.Qt.ToolBarArea.BottomToolBarArea  # Anything else means bottom.


def remove_old_pieces(main_window):
    """Remove any toolbar or light left over from an earlier run of this file.

    Why: re-running the .ms runs this file again. Without this, every run
    would add one more light. We find the old pieces by their objectName,
    which stays the same between runs.
    """
    for old_toolbar in main_window.findChildren(QtWidgets.QToolBar, TOOLBAR_OBJECT_NAME):
        old_toolbar.setObjectName("")              # So a search in this same moment cannot find it again.
        main_window.removeToolBar(old_toolbar)     # Take it out of the main window's toolbar areas.
        old_toolbar.deleteLater()                  # Qt deletes it safely once the current event is done.

    for old_light in main_window.findChildren(QtWidgets.QWidget, LIGHT_OBJECT_NAME):
        old_light.setObjectName("")
        old_light.hide()
        old_light.deleteLater()                    # Deleting a widget also takes it out of its layout.


def add_light_in_toolbar(main_window, light):
    """Put the light in our own toolbar on Max's main window. Returns the toolbar."""
    toolbar = QtWidgets.QToolBar(TOOLBAR_TITLE, main_window)  # Parented to the main window: Qt keeps it alive.
    toolbar.setObjectName(TOOLBAR_OBJECT_NAME)                # Stable name: lets the next run find and remove it.
    toolbar.setMovable(bool(TOOLBAR_MOVABLE))
    toolbar.addWidget(light)
    main_window.addToolBar(chosen_toolbar_area(), toolbar)
    return toolbar


def try_add_light_next_to_security_light(main_window, light):
    """Try to put the light right after Max's "Safe Scene Script Execution" indicator.

    UNDOCUMENTED ROUTE - NOT TESTED - MAY BREAK IN A MAX UPDATE.
    Autodesk does not document how its status bar is built. We look for a
    widget whose tooltip mentions SECURITY_LIGHT_TOOLTIP_TEXT, then insert our
    light into its parent's box layout just after it. Returns True on success,
    False (with one printed line) when anything is not as expected, so the
    caller can fall back to the toolbar.
    """
    try:
        matches = [widget for widget in main_window.findChildren(QtWidgets.QWidget)
                   if SECURITY_LIGHT_TOOLTIP_TEXT in (widget.toolTip() or "")]
        if not matches:
            print_message("security light not found, using the toolbar instead")
            return False

        security_light = matches[0]  # The first match; findChildren searches outer widgets first.
        parent_widget = security_light.parentWidget()
        parent_layout = parent_widget.layout() if parent_widget is not None else None
        if not isinstance(parent_layout, QtWidgets.QBoxLayout):
            print_message("security light has no row layout, using the toolbar instead")
            return False

        position = parent_layout.indexOf(security_light)
        if position < 0:
            print_message("security light is not in its parent's layout, using the toolbar instead")
            return False

        parent_layout.insertWidget(position + 1, light)  # Also re-parents the light to that row.
        return True
    except Exception as place_error:
        print_message("could not place next to the security light (" + str(place_error)
                      + "), using the toolbar instead")
        return False


# =============================================================================
# 9. PUBLIC FUNCTIONS
#    These three names are the contract with V1_NoteTracker.ms. None of them
#    ever raises: errors become one printed "NoteTracker: ..." line.
# =============================================================================

def build_light_now(main_window):
    """Remove old pieces, make a new light, host it, and paint the first state."""
    global kept_toolbar, kept_light

    remove_old_pieces(main_window)
    kept_toolbar = None
    kept_light = None

    light = NoteTrackerLight()

    placed = False
    if PLACE_NEXT_TO_SECURITY_LIGHT:
        placed = try_add_light_next_to_security_light(main_window, light)
    if not placed:
        kept_toolbar = add_light_in_toolbar(main_window, light)

    kept_light = light
    light.show()
    refresh_light_safely()  # Paint whatever gV1NoteTrack holds right now.


def build_attempt(attempt_number):
    """One try at building. Retries later if Max's main window is not ready yet.

    The .ms may run this file while Max is still starting, before the main
    window exists. So we wait STARTUP_RETRY_DELAY_MS and try again, up to
    STARTUP_RETRY_COUNT times, then give up with one printed line.
    """
    try:
        main_window = get_main_window()
        if main_window is None:
            if attempt_number < STARTUP_RETRY_COUNT:
                QtCore.QTimer.singleShot(STARTUP_RETRY_DELAY_MS,
                                         lambda: build_attempt(attempt_number + 1))
            else:
                print_message("Max main window not found after "
                              + str(STARTUP_RETRY_COUNT) + " tries, light not shown")
            return
        build_light_now(main_window)
    except Exception as build_error:
        print_message("could not build the light: " + str(build_error))


def v1_notetracker_build():
    """Build or rebuild the light. Safe to call any number of times.

    The real build is scheduled with QTimer.singleShot(0, ...): it runs on the
    next turn of Qt's event loop, after the MAXScript that called us has
    finished and Max's window is more likely to be complete.
    """
    if not IMPORTS_OK:
        print_message("cannot build, Qt or Max modules missing: " + IMPORT_PROBLEM)
        return
    try:
        QtCore.QTimer.singleShot(0, lambda: build_attempt(1))
    except Exception as schedule_error:
        print_message("could not schedule the build: " + str(schedule_error))


def refresh_light_safely():
    """Re-read gV1NoteTrack and repaint the light. Never raises."""
    global kept_light
    if not IMPORTS_OK or kept_light is None:
        return  # Nothing built yet; build_light_now refreshes once it is ready.
    try:
        kept_light.show_state(read_tracker_state())
    except RuntimeError:
        # The Qt widget was deleted underneath us (for example Max closed the
        # toolbar's parent). Forget it so we stop trying.
        kept_light = None
    except Exception as refresh_error:
        print_message("refresh failed: " + str(refresh_error))


def v1_notetracker_refresh():
    """Called by MAXScript after every check and clean. Repaints the light. Never raises."""
    try:
        refresh_light_safely()
    except Exception:
        pass  # Belt and braces: nothing may ever escape into a MAXScript callback.


def v1_notetracker_remove():
    """Take the light away (toolbar and/or the widget next to Max's light). Never raises."""
    global kept_toolbar, kept_light
    if not IMPORTS_OK:
        return
    try:
        main_window = get_main_window()
        if main_window is not None:
            remove_old_pieces(main_window)
    except Exception as remove_error:
        print_message("could not remove the light: " + str(remove_error))
    kept_toolbar = None
    kept_light = None


# Also store the public functions on Python's `builtins` module.
# Why: python.ExecuteFile runs this file as __main__ and the 3ds Max docs say
# its global names persist, so python.Execute "v1_notetracker_refresh()"
# should find them. But if a Max version ever runs those two in different
# namespaces, Python still finds a name on `builtins` from ANY namespace,
# because builtins is always searched last. Re-running this file replaces
# these entries with the new functions.
builtins.v1_notetracker_refresh = v1_notetracker_refresh
builtins.v1_notetracker_build = v1_notetracker_build
builtins.v1_notetracker_remove = v1_notetracker_remove


# =============================================================================
# 10. START
#    Running this file (python.ExecuteFile from V1_NoteTracker.ms) builds the
#    light straight away. Re-running it replaces the old light, never doubles it.
# =============================================================================

if not IMPORTS_OK:
    print_message("Qt or Max modules could not be loaded, light not shown: " + IMPORT_PROBLEM)
else:
    v1_notetracker_build()
