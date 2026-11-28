// One definition of "interactive", shared by the source guard (test/rules.ts: does this component need a focus ring and an
// accessible-name test?) and the rendered-tree check (test/support/rendered.ts: may this element carry a handler?).

/** ARIA widget roles: an element with one of these is a control and must be focusable. `status`, `tooltip`, `alert`, `dialog`
 * and the landmark roles are NOT here: they announce or label, they do not take input. */
export const INTERACTIVE_ROLES: readonly string[] = ['button', 'link', 'checkbox', 'radio', 'switch', 'tab', 'menuitem', 'menuitemcheckbox', 'menuitemradio', 'option', 'slider', 'spinbutton', 'textbox', 'combobox', 'searchbox', 'treeitem', 'gridcell'];

/** Native elements that are focusable and activate on their own (`a` only with an `href`, `input` never `hidden`). */
export const NATIVE_INTERACTIVE_SELECTOR = 'button, a[href], input:not([type="hidden"]), select, textarea, summary';

/** Event handler props that make an element act on the user: React names, as they appear in a host node's props. */
export const HANDLER_PROPS: readonly string[] = ['onClick', 'onDoubleClick', 'onMouseDown', 'onMouseUp', 'onPointerDown', 'onPointerUp', 'onKeyDown', 'onKeyUp', 'onKeyPress', 'onTouchStart', 'onTouchEnd'];
