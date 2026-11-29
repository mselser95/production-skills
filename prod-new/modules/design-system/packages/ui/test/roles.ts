// One definition of "interactive" for the rendered-tree checks (test/support/rendered.ts: may this element carry a handler? does this
// component render something a keyboard user can focus, so it needs a focus ring and an accessible-name test?).

/** ARIA widget roles: an element with one of these is a control and must be focusable. `status`, `tooltip`, `alert`, `dialog`
 * and the landmark roles are NOT here: they announce or label, they do not take input. */
export const INTERACTIVE_ROLES: readonly string[] = ['button', 'link', 'checkbox', 'radio', 'switch', 'tab', 'menuitem', 'menuitemcheckbox', 'menuitemradio', 'option', 'slider', 'spinbutton', 'textbox', 'combobox', 'searchbox', 'treeitem', 'gridcell'];

/** Native elements that are focusable and activate on their own (`a` only with an `href`, `input` never `hidden`). */
export const NATIVE_INTERACTIVE_SELECTOR = 'button, a[href], input:not([type="hidden"]), select, textarea, summary';

/**
 * Roles of COMPOSITE widgets (WAI-ARIA Authoring Practices: dialog, tabs, listbox, menu, grid, tree, radio group, toolbar). A
 * composite element is a container: key events reach it only from a focused descendant (or from itself when it holds focus),
 * so a KEY handler on it is how the pattern's keyboard interface is written. Pointer and click handlers on it stay findings.
 */
export const COMPOSITE_ROLES: readonly string[] = ['dialog', 'alertdialog', 'tablist', 'listbox', 'menu', 'menubar', 'grid', 'tree', 'treegrid', 'radiogroup', 'toolbar'];

/**
 * Widget roles of the children of a composite whose container manages focus with `aria-activedescendant` (Authoring Practices:
 * "Managing focus in composites using aria-activedescendant"): DOM focus stays on the container, so these children need no
 * tabindex, may carry click and pointer handlers, and each needs an `id` the container can point at.
 */
export const ACTIVE_DESCENDANT_CHILD_ROLES: readonly string[] = ['option', 'treeitem', 'gridcell', 'menuitem', 'menuitemcheckbox', 'menuitemradio', 'tab'];

/** Dialog roles: Authoring Practices ("Dialog (Modal)") require focus to move into the dialog when it opens. */
export const DIALOG_ROLES: readonly string[] = ['dialog', 'alertdialog'];

/**
 * Base names of the events that make an element act on, or react to, the user. One table: `HANDLER_PROPS` is every name below
 * as `on<Base>` and `on<Base>Capture` (React names, as they appear in a host node's props). Hover-only interactivity
 * (`onMouseEnter`) is a handler too: a tooltip trigger must be focusable anyway.
 */
export const EVENT_BASES: readonly string[] = [
  'Click', 'DoubleClick', 'AuxClick', 'ContextMenu',
  'MouseDown', 'MouseUp', 'MouseEnter', 'MouseLeave', 'MouseOver', 'MouseOut',
  'PointerDown', 'PointerUp', 'PointerEnter', 'PointerLeave', 'PointerOver', 'PointerOut',
  'KeyDown', 'KeyUp', 'KeyPress',
  'TouchStart', 'TouchEnd',
  'Drag', 'DragStart', 'DragEnd', 'DragEnter', 'DragLeave', 'DragOver', 'Drop',
];
export const HANDLER_PROPS: readonly string[] = EVENT_BASES.flatMap((b) => [`on${b}`, `on${b}Capture`]);

/** The handlers a composite container may carry: keyboard only. */
export const KEY_HANDLER_PROPS: readonly string[] = ['onKeyDown', 'onKeyUp', 'onKeyDownCapture', 'onKeyUpCapture'];
