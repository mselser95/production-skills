import { describe, expect, it } from 'vitest';
import { consoleProblems } from '../e2e/support/console-allowance.ts';

describe('the console error allowance lets through exactly one matching error', () => {
  it('accepts the one expected message and nothing else', () => expect(consoleProblems(['Error: forced README failure at x'], ['forced README failure'])).toEqual([]));
  it('fails when the expected message did not happen', () => expect(consoleProblems([], ['forced README failure'])).toEqual(['expected exactly one console error containing "forced README failure", saw 0']));
  it('fails on two matching messages', () => expect(consoleProblems(['forced README failure 1', 'forced README failure 2'], ['forced README failure'])).toEqual(['expected exactly one console error containing "forced README failure", saw 2', 'forced README failure 2']));
  it('fails on a message nothing expects, and with no expectation at all', () => {
    expect(consoleProblems(['other', 'forced README failure'], ['forced README failure'])).toEqual(['other']);
    expect(consoleProblems(['boom'], [])).toEqual(['boom']);
  });
  it('an empty expected text matches nothing', () => expect(consoleProblems(['x'], [''])).toEqual(['expected exactly one console error containing "", saw 0', 'x']));
});
