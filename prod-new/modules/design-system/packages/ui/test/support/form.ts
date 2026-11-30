/** The element as the native input it must be: fails loudly when a control is built from anything else. */
export function inputOf(element: HTMLElement): HTMLInputElement {
  if (!(element instanceof HTMLInputElement)) throw new Error(`expected a native <input>, found <${element.localName}>`);
  return element;
}

/** The element as the native textarea it must be: fails loudly when a control is built from anything else. */
export function textareaOf(element: HTMLElement): HTMLTextAreaElement {
  if (!(element instanceof HTMLTextAreaElement)) throw new Error(`expected a native <textarea>, found <${element.localName}>`);
  return element;
}

/** The text of every element the control's `aria-describedby` points at, in order; a dangling id shows up as `<missing id>`. */
export function descriptionOf(element: HTMLElement): string[] {
  return (element.getAttribute('aria-describedby') ?? '')
    .split(/\s+/)
    .filter((id) => id !== '')
    .map((id) => element.ownerDocument.getElementById(id)?.textContent ?? `<missing ${id}>`);
}
