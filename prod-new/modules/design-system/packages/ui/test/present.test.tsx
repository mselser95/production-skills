// provenance: candidate; ttl: 2027-06-30; subject: isPresent means React would render something for the slot (empty arrays, arrays of absent items and empty fragments are absent)
import { Fragment, createElement } from 'react';
import type { ReactNode } from 'react';
import { describe, expect, it } from 'vitest';
import { isPresent } from '../src/internal/present.ts';

describe('isPresent', () => {
  it.each<[string, ReactNode]>([
    ['undefined', undefined],
    ['null', null],
    ['true', true],
    ['false', false],
    ['the empty string', ''],
    ['an empty array', []],
    ['[null]', [null]],
    ['[false, ""]', [false, '']],
    ['a nested array of absent items', [[null], [[false]]]],
    ['an empty fragment', createElement(Fragment)],
    ['a fragment of absent children', createElement(Fragment, null, null, false, '')],
    ['a fragment of a fragment of nothing', createElement(Fragment, null, createElement(Fragment, null, []))],
  ])('%s is absent', (_name, node) => {
    expect(isPresent(node)).toBe(false);
  });

  it.each<[string, ReactNode]>([
    ['a word', 'x'],
    ['0', 0],
    ['a space', ' '],
    ['an element', createElement('b', null, 'x')],
    ['an empty element (it still renders)', createElement('i')],
    ['an array with one present item', [null, 'x']],
    ['an array holding 0', [false, 0]],
    ['a nested array with a present item', [[null], [[' ']]]],
    ['a fragment with a present child', createElement(Fragment, null, null, 'x')],
    ['a fragment holding a present array', createElement(Fragment, null, [false, 0])],
  ])('%s is present', (_name, node) => {
    expect(isPresent(node)).toBe(true);
  });
});
