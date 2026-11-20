// Appearance: how frames and windows are drawn, independent of colour,
// after Claymore's ClayAppearance (external/imgui/imgui_clay_chrome.h in
// ryan/claymore). Each axis persists by the same id string Claymore uses.
// Claymore's tab and panel axes are for its docking layout, which std.ui
// does not have, and std.ui draws square corners, so those axes and the
// corner radius are left out.

// ControlStyle is how buttons, fields, checkboxes and sliders are drawn.
enum ControlStyle {
    Soft,           // filled, borderless controls (outlined on light themes)
    Outlined,       // thin outline, little fill
    Flat,           // no chrome until hovered
    Underlined,     // fields are a line under the text
    Pixel,          // notched stickers with a highlight and a hard shadow
}

// WindowStyle is how a window stands off what is behind it.
enum WindowStyle {
    Soft,           // soft drop shadow
    Glass,          // soft shadow over a slightly see-through surface
    Outline,        // a clear outline and no shadow
    Flat,           // lifted by colour alone
    HardShadow,     // unblurred offset shadow
}

enum Density { Compact, Comfortable, Spacious }

// Preset names a combination of the axes. Picking one fills every axis;
// changing an axis afterwards makes the look a custom one.
enum Preset {
    Modern,         // filled controls, soft shadows (the default)
    Studio,         // dense, outlined, for big layouts
    Minimal,        // no chrome until it is needed
    Soft,           // room to breathe, glass windows
    Floating,       // Modern here: in Claymore its panels float apart
    Blueprint,      // thin outlines and underlined fields
    Pixel,          // stickers with hard shadows, as in Pyxra
}

struct Appearance {
    ControlStyle controls = ControlStyle.Soft;
    WindowStyle windows = WindowStyle.Soft;
    Density density = Density.Comfortable;
}

impl Appearance {
    fn fromPreset(Preset p) : Appearance {
        match p {
            Modern => Appearance {},
            Studio => Appearance { controls: ControlStyle.Outlined, windows: WindowStyle.Outline, density: Density.Compact },
            Minimal => Appearance { controls: ControlStyle.Flat },
            Soft => Appearance { windows: WindowStyle.Glass, density: Density.Spacious },
            Floating => Appearance {},
            Blueprint => Appearance { controls: ControlStyle.Underlined, windows: WindowStyle.Outline, density: Density.Compact },
            Pixel => Appearance { controls: ControlStyle.Pixel, windows: WindowStyle.HardShadow },
        }
    }

    // preset is the first preset this appearance equals, or null for a custom mix.
    fn preset(view self) : Preset? {
        for p in Preset.all() {
            if Appearance.fromPreset(p) == self { return p; }
        }
        null
    }
}

impl Preset {
    fn all() : List<Preset> {
        [Preset.Modern, Preset.Studio, Preset.Minimal, Preset.Soft, Preset.Floating, Preset.Blueprint, Preset.Pixel]
    }

    fn id(view self) : str {
        match self {
            Modern => "modern", Studio => "studio", Minimal => "minimal", Soft => "soft",
            Floating => "floating", Blueprint => "blueprint", Pixel => "pixel",
        }
    }

    fn name(view self) : str {
        match self {
            Modern => "Modern", Studio => "Studio", Minimal => "Minimal", Soft => "Soft",
            Floating => "Floating", Blueprint => "Blueprint", Pixel => "Pixel",
        }
    }

    fn fromId(view str id) : Preset? {
        for p in Preset.all() {
            if p.id() == id { return p; }
        }
        null
    }
}

impl ControlStyle {
    fn all() : List<ControlStyle> {
        [ControlStyle.Soft, ControlStyle.Outlined, ControlStyle.Flat, ControlStyle.Underlined, ControlStyle.Pixel]
    }

    fn id(view self) : str {
        match self { Soft => "soft", Outlined => "outlined", Flat => "flat", Underlined => "underlined", Pixel => "pixel" }
    }

    fn name(view self) : str {
        match self { Soft => "Filled", Outlined => "Outlined", Flat => "Flat", Underlined => "Underlined", Pixel => "Pixel" }
    }

    fn fromId(view str id) : ControlStyle? {
        for c in ControlStyle.all() {
            if c.id() == id { return c; }
        }
        null
    }
}

impl WindowStyle {
    fn all() : List<WindowStyle> {
        [WindowStyle.Soft, WindowStyle.Glass, WindowStyle.Outline, WindowStyle.Flat, WindowStyle.HardShadow]
    }

    fn id(view self) : str {
        match self { Soft => "soft", Glass => "glass", Outline => "outline", Flat => "flat", HardShadow => "hard" }
    }

    fn name(view self) : str {
        match self { Soft => "Soft shadow", Glass => "Glass", Outline => "Outline", Flat => "Flat", HardShadow => "Hard shadow" }
    }

    fn fromId(view str id) : WindowStyle? {
        for w in WindowStyle.all() {
            if w.id() == id { return w; }
        }
        null
    }
}

impl Density {
    fn all() : List<Density> { [Density.Compact, Density.Comfortable, Density.Spacious] }

    fn id(view self) : str { match self { Compact => "compact", Comfortable => "comfortable", Spacious => "spacious" } }

    fn name(view self) : str { match self { Compact => "Compact", Comfortable => "Comfortable", Spacious => "Spacious" } }

    fn fromId(view str id) : Density? {
        for d in Density.all() {
            if d.id() == id { return d; }
        }
        null
    }

    // factor scales vertical padding and spacing.
    fn factor(view self) : f32 { match self { Compact => 0.72, Comfortable => 1.0, Spacious => 1.32 } }
}
