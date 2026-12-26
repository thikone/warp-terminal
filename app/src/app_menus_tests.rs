use enum_iterator::all;
use warp_core::features::FeatureFlag;
use warpui::App;
use warpui::keymap::Keystroke;
use warpui::platform::menu::MenuItem;

use super::{default_name, menu_bar};
use crate::util::bindings::{CustomAction, custom_tag_to_keystroke};
use crate::workspace::view::tests::initialize_app;

/// Actions that have a default shortcut but, on purpose or by inheritance, no
/// menu item. On macOS the shortcut of anything listed here does not fire.
const ACTIONS_WITHOUT_MENU_ITEM: &[CustomAction] = &[
    // Unused: tab switching is bound with `with_mac_key_binding` instead.
    CustomAction::ActivateNextTab,
    CustomAction::ActivatePreviousTab,
    // Neither bound nor in the menu while `AvatarInTabBar` is on.
    CustomAction::ToggleResourceCenter,
    // The zoom items replace these while `UIZoom` is on. Notebooks still bind
    // them, so their font size shortcuts are dead on macOS (as upstream).
    CustomAction::IncreaseFontSize,
    CustomAction::DecreaseFontSize,
    CustomAction::ResetFontSize,
];

fn collect_items(items: &[MenuItem], collected: &mut Vec<(String, Option<Keystroke>)>) {
    for item in items {
        if let MenuItem::Custom(item) = item {
            collected.push((
                item.properties.name.clone(),
                item.properties.keystroke.clone(),
            ));
            collect_items(item.submenu.as_deref().unwrap_or_default(), collected);
        }
    }
}

/// On macOS a [`CustomAction`]'s shortcut is only ever caught by a menu item, so
/// an action with a default shortcut and no item works on Windows and Linux but
/// silently does nothing here.
#[test]
fn test_custom_action_shortcuts_have_menu_items() {
    // The flags the menus depend on, as the shipped build sets them.
    let _flags = [
        FeatureFlag::AvatarInTabBar.override_enabled(true),
        FeatureFlag::GlobalSearch.override_enabled(true),
        FeatureFlag::UIZoom.override_enabled(true),
    ];

    App::test((), |mut app| async move {
        // Registers the workspace bindings, among others.
        initialize_app(&mut app);
        app.update(|ctx| {
            crate::pane_group::init(ctx);
            crate::terminal::init(ctx);
            crate::input::init(ctx);
            crate::editor::init(ctx);
            crate::workflows::init(ctx);
            crate::undo_close::init(ctx);

            // Building an item for an action that has no binding panics in
            // `default_name`, which covers the opposite mistake.
            let mut items = vec![];
            for menu in menu_bar(ctx).menus {
                collect_items(&menu.menu_items, &mut items);
            }

            // Four of these have no shortcut, so the check below would not miss them.
            for name in ["Output", "Block", "Session"] {
                for verb in ["Save", "Stream"] {
                    let title = format!("{verb} {name} to File...");
                    assert!(
                        items.iter().any(|(item, _)| *item == title),
                        "`{title}` should be in the menu bar"
                    );
                }
            }

            let missing: Vec<_> = all::<CustomAction>()
                .filter(|action| !ACTIONS_WITHOUT_MENU_ITEM.contains(action))
                .filter_map(|action| {
                    let keystroke = custom_tag_to_keystroke(action.into())?;
                    let name = match action {
                        // These items are built by hand with fixed names.
                        CustomAction::AddWindow => "New Window".to_owned(),
                        CustomAction::NewTab => "New Terminal Tab".to_owned(),
                        CustomAction::ReopenClosedSession => "Reopen closed session".to_owned(),
                        _ => default_name(action, ctx),
                    };
                    let item = (name, Some(keystroke));
                    (!items.contains(&item)).then_some((action, item))
                })
                .collect();

            assert!(
                missing.is_empty(),
                "these shortcuts do nothing on macOS; add a menu item in app_menus.rs, or bind \
                 the key with `with_mac_key_binding`: {missing:#?}"
            );
        });
    });
}
