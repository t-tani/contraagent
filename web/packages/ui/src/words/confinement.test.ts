import { describe, expect, it } from 'vitest';
import { confinementFacts, refusedRequest } from './confinement.js';

describe('confinement', () => {
  it('counts what the egress let through and what it refused', () => {
    expect(confinementFacts({ held: true, requests: 14, refused: 2, first_refused: [] })).toBe('12 allowed | 2 refused');
  });

  it('says first that a confinement did not hold', () => {
    expect(confinementFacts({ held: false, requests: 0, refused: 0, first_refused: [] })).toBe('Did not hold | 0 allowed | 0 refused');
  });

  it('names a refused request by its name, its port and why', () => {
    expect(refusedRequest({ name: 'unlisted.example', port: 443, why: 'name' })).toBe('unlisted.example:443 (name not listed)');
  });
});
