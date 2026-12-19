import { runRelative } from '@contraagent/api';
// How a round is named and explained to the reader (render time: msg()).
import { msg, str } from '@lit/localize';
import { attemptLabel } from './attempts.js';
import { stopLabel } from './stop.js';
import type { RoundInfo } from '../core/events.js';

/**
 * A round's name, as a round, never as its attempt: "First round", "Correction round 1", "Model
 * switch", "Answer round 1"; with more than one attempt, after its attempt's name: "Attempt 2,
 * first round", "Attempt 2, correction round 1". `name` is the name of the round's attempt
 * (`attemptNames`: "Attempt 1, resumed run" in a resumed run).
 */
export function roundLabel(r: RoundInfo, tries: number, name = attemptLabel(r.tryNo - 1)): string {
  if (tries > 1) {
    if (r.answerNo) return msg(str`${name}, answer round ${r.answerNo}`);
    if (r.fixupNo) return msg(str`${name}, correction round ${r.fixupNo}`);
    if (r.hopNo) return msg(str`${name}, model switch`);
    return msg(str`${name}, first round`);
  }
  if (r.answerNo) return msg(str`Answer round ${r.answerNo}`);
  if (r.fixupNo) return msg(str`Correction round ${r.fixupNo}`);
  if (r.hopNo) return msg('Model switch');
  return msg('First round');
}

/** One phrase on what this round was, for its prompt's heading; `resumed`: its attempt is the first of a resumed run. */
export function roundWhy(r: RoundInfo, resumed = false): string {
  if (r.answerNo) return msg('same agent session, after an answer');
  if (r.fixupNo) return msg('same agent session, after failed checks');
  if (r.hopNo) return msg('new agent session on the next model');
  if (r.tryNo > 1 && resumed) return msg('new agent session in the resumed run');
  if (r.tryNo > 1) return msg(str`new agent session after attempt ${r.tryNo - 1} failed`);
  return msg('first agent session');
}

/** A switched round's model, why it stopped, and the next model: `primary-model: rate limited → fallback-model`. */
export function switchText(r: RoundInfo): string {
  const from = r.model || msg('model');
  return r.switchedTo
    ? msg(str`${from}: ${stopLabel(r.switchedStop)} → ${r.switchedTo}`)
    : msg(str`${from}: ${stopLabel(r.switchedStop)} → next model`);
}

/** The ✓ / ✕ mark, its word for screen readers and its tooltip. */
export function roundMark(r: RoundInfo, run: string): [mark: string, word: string, tip: string] {
  switch (r.result) {
    case 'ok':
      return ['✓', msg('passed'), msg('Output passed checks')];
    case 'rejected':
      return ['✕', msg('failed checks'), msg('Output failed checks')];
    case 'switched':
      return ['✕', stopLabel(r.switchedStop), switchText(r)];
    case 'failed':
      return ['✕', msg('failed'), runRelative(r.row?.reason, run) || stopLabel(r.row?.stop)];
    default:
      return ['', '', ''];
  }
}
