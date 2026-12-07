//! Тонкий gdext-мост ядра «Шпангоут» в Godot 4.5. Никакой физики здесь нет.

use godot::prelude::*;

mod ship_body;

struct ShipyardExtension;

#[gdextension]
unsafe impl ExtensionLibrary for ShipyardExtension {}
