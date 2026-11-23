// windowstate on macOS: the screens are not asked (AppKit keeps a window
// on a screen when it is shown).

fn screenBounds() : (int, int, int, int)? { null }

const CLAMP_NEGATIVE = false;
