// Words for what each model was used for in a run (`Plan.models`).
import type { ModelMeasure, ModelUsage } from '@contraagent/api';
import { modelTokens } from '@contraagent/api';
import { msg } from '@lit/localize';
import { fmtDur, tokenCount } from './format.js';
import { costText, costTip } from './cost.js';

/** A measure's name: the name of the column it is in, too. */
export function measureLabel(m: ModelMeasure): string {
  switch (m) {
    case 'cost':
      return msg('Cost');
    case 'tokens':
      return msg('Tokens');
    case 'time':
      return msg('Time');
    case 'sessions':
      return msg('Agent sessions');
  }
}

/** What a measure counts, for its tooltip. */
export function measureTip(m: ModelMeasure): string {
  switch (m) {
    case 'cost':
      return msg('Reported by the coding agent');
    case 'tokens':
      return msg('Input, output, cache read and cache write');
    case 'time':
      return msg('Time of the agent sessions, summed');
    case 'sessions':
      return msg('Agent sessions started on the model');
  }
}

/** A model's amount of `measure` in words: `$0.12`, `12.3k`, `2m 05s`, `4`; a cost as `costText` writes it. */
export function measureText(u: ModelUsage, m: ModelMeasure): string {
  switch (m) {
    case 'cost':
      return costText(u.cost_usd, u.cost_unknown);
    case 'tokens':
      return tokenCount(modelTokens(u));
    case 'time':
      return fmtDur(u.wall_s ?? 0);
    case 'sessions':
      return String(u.sessions);
  }
}

/** What a model's amount of `measure` holds past its words, for its tooltip: a cost's `not reported`; '' else. */
export const measureTextTip = (u: ModelUsage, m: ModelMeasure): string => (m === 'cost' ? costTip(u.cost_usd, u.cost_unknown) : '');

/** The name the parts of a share past the colours fold into. */
export const otherModels = (): string => msg('Other models');
