// Where an attempt ran: on a worker (`JournalRow.worker`, `Hop.worker`), or on the run's host.
import { msg } from '@lit/localize';

type Placed = { readonly worker?: string | null; readonly hops?: readonly { readonly worker?: string | null }[] | null };

/** The worker an attempt or a hop ran on; "none" for the run's own host. */
export const workerLabel = (w: string | null | undefined): string => w || msg('none', { id: 'none', desc: 'An empty value' });

/** Whether any of `rows` ran on a worker, on any hop: only then is the worker shown. */
export const anyWorker = (rows: readonly Placed[]): boolean => rows.some((r) => !!r.worker || (r.hops ?? []).some((h) => !!h.worker));
