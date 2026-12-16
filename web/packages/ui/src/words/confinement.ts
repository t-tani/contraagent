// How a worker confined a hop's launch (`Hop.confinement`): its egress's counts and the first requests it refused.
import type { HopConfinement, RefusedRequest } from '@contraagent/api';
import { msg, str } from '@lit/localize';
import { facts } from './format.js';

/** Why the egress refused a request (`RefusedRequest.why`), in words. */
export function refusedWhy(why: RefusedRequest['why']): string {
  switch (why) {
    case 'method':
      return msg('request not accepted', { desc: 'A request of a kind the egress does not take' });
    case 'name':
      return msg('name not listed', { desc: 'A host name the confinement does not list' });
    case 'unresolved':
      return msg('name not resolved', { desc: 'A host name that resolves to no address' });
    case 'address':
      return msg('address refused', { desc: 'An address of the worker host, loopback or link-local' });
  }
}

/** One refused request: `name:port (why)`. */
export const refusedRequest = (r: RefusedRequest): string => msg(str`${r.name}:${r.port} (${refusedWhy(r.why)})`);

/** The egress's counts of a confined launch: `12 allowed | 2 refused`, after `Did not hold` when the confinement did not hold. */
export const confinementFacts = (c: HopConfinement): string =>
  facts(
    c.held ? '' : msg('Did not hold', { desc: 'A confinement that did not hold' }),
    msg(str`${Math.max(c.requests - c.refused, 0)} allowed`, { desc: 'Requests the egress let through' }),
    msg(str`${c.refused} refused`, { desc: 'Requests the egress refused' }),
  );
