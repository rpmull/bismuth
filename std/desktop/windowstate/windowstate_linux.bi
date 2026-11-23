// windowstate on Linux: the screens are not asked (X11 and Wayland differ,
// and Wayland places windows itself).

fn screenBounds() : (int, int, int, int)? { null }

const CLAMP_NEGATIVE = true;
