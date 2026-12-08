<script lang="ts">
export const BUTTON_VARIANTS = ['primary', 'secondary', 'destructive'] as const;
export const BUTTON_SIZES = ['sm', 'md', 'lg', 'xl'] as const;
export type ButtonVariant = (typeof BUTTON_VARIANTS)[number];
export type ButtonSize = (typeof BUTTON_SIZES)[number];
</script>

<script setup lang="ts">
// The Vue Button over the design-system stylesheet: the same class names, variants, sizes and states as the React `Button` in
// `@ds-scope/ui` (`ds-button`, `ds-button--<variant>`, `ds-button--<size>`, `ds-button--loading`, the icon and spinner spans), and the same
// accessibility contract: a native <button type="button">, a busy button stays focusable (`aria-disabled`, not `disabled`), announces
// `aria-busy`, and neither emits `click` nor submits its form. The stylesheet is the design system's own: nothing here restyles it.
import { computed, useAttrs, useSlots } from 'vue';
import type { Slot } from 'vue';
import { Comment, Text } from 'vue';
import '@ds-scope/ui/css/Button';

const props = withDefaults(defineProps<{ variant?: ButtonVariant; size?: ButtonSize; loading?: boolean; type?: 'button' | 'submit' | 'reset' }>(), {
  variant: 'primary',
  size: 'md',
  loading: false,
  type: 'button',
});
// Declared, so the listener is NOT a fallthrough attribute: only `onClick` below can call it, and it does not while loading.
const emit = defineEmits<{ click: [event: MouseEvent] }>();
const slots = useSlots();
// The caller's attributes go on the <button> FIRST and the component's own aria values after them, so while loading the component's wins
// (a caller's aria-disabled="false" must not make a busy button announce itself as enabled). `inheritAttrs: false` turns the automatic merge off.
defineOptions({ inheritAttrs: false });
const attrs = useAttrs();
type Aria = boolean | 'true' | 'false' | undefined;
const ariaOf = (name: 'aria-busy' | 'aria-disabled'): Aria => {
  if (props.loading) return true;
  const value = attrs[name]; // `unknown`: narrowed by a check, not asserted
  return value === true || value === false || value === 'true' || value === 'false' ? value : undefined;
};

/** A slot holds something when it renders a node that is not a comment and not empty text: React renders nothing for null, false and the empty string, and so does this. */
function filled(slot: Slot | undefined): boolean {
  if (slot === undefined) return false;
  return slot().some((node) => node.type !== Comment && !(node.type === Text && (node.children === '' || node.children === undefined)));
}
const hasLabel = computed(() => filled(slots['default']));
const hasLeading = computed(() => filled(slots['leadingIcon']));
const hasTrailing = computed(() => filled(slots['trailingIcon']));
// One rule: the button does not change size when it starts loading. The spinner takes the place of the leading icon, or, with no label and
// no leading icon, the trailing one; only a button with no icon to take over (a label alone) gets the spinner beside the label.
const overLeading = computed(() => props.loading && hasLeading.value);
const overTrailing = computed(() => props.loading && !hasLabel.value && !hasLeading.value && hasTrailing.value);
const beside = computed(() => props.loading && !overLeading.value && !overTrailing.value);

function onClick(event: MouseEvent): void {
  if (props.loading) {
    // aria-disabled does not stop a submit button from submitting: stop it here.
    event.preventDefault();
    return;
  }
  emit('click', event);
}
</script>

<template>
  <button
    v-bind="attrs"
    :type="type"
    :class="['ds-button', `ds-button--${variant}`, `ds-button--${size}`, { 'ds-button--loading': loading }]"
    :aria-busy="ariaOf('aria-busy')"
    :aria-disabled="ariaOf('aria-disabled')"
    @click="onClick"
  >
    <span v-if="beside" class="ds-button__spinner" aria-hidden="true" />
    <span v-if="hasLeading" :class="['ds-button__icon', { 'ds-button__icon--busy': overLeading }]" aria-hidden="true">
      <slot name="leadingIcon" />
      <span v-if="overLeading" class="ds-button__spinner" aria-hidden="true" />
    </span>
    <span v-if="hasLabel" class="ds-button__label"><slot /></span>
    <span v-if="hasTrailing" :class="['ds-button__icon', { 'ds-button__icon--busy': overTrailing }]" aria-hidden="true">
      <slot name="trailingIcon" />
      <span v-if="overTrailing" class="ds-button__spinner" aria-hidden="true" />
    </span>
  </button>
</template>
