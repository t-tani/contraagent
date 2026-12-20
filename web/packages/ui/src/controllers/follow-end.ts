// Following the end of a list that grows while the reader watches it: while they are
// at its end, what arrives scrolls into view; once they scroll up, the list stays
// where they are.
import type { ReactiveController, ReactiveControllerHost } from 'lit';

/** Within this many pixels of the end, the reader is at the end. */
const END_PX = 48;

/**
 * Keeps the end of `scroller()` in view across an update that adds to it (`arrive`), when the
 * reader was at the end as the update began; or, after the next update, shows its start or its
 * end (`show`), for a list just opened. An update that only changes what is there (a value the
 * reader opened) leaves the position as it is.
 */
export class FollowEndController implements ReactiveController {
  /** The reader was at the end as the update began. */
  private atEnd = true;
  /** The next update adds to the list. */
  private arrived = false;
  /** Where the next update puts the reader, wherever they are; null: where they are. */
  private place: 'start' | 'end' | null = null;

  constructor(
    host: ReactiveControllerHost,
    private readonly scroller: () => HTMLElement | null | undefined,
  ) {
    host.addController(this);
  }

  /** What the next update brings is added at the end. */
  arrive(): void {
    this.arrived = true;
  }

  /** The next update shows the start or the end of the list. */
  show(place: 'start' | 'end'): void {
    this.place = place;
  }

  hostUpdate(): void {
    const sc = this.scroller();
    // a list not drawn yet, or hidden, keeps what it read last
    if (sc?.clientHeight) this.atEnd = sc.scrollHeight - sc.scrollTop - sc.clientHeight < END_PX;
  }

  hostUpdated(): void {
    const arrived = this.arrived && this.atEnd;
    this.arrived = false;
    const sc = this.scroller();
    // a place asked for waits for the list to be drawn
    if (!sc || (!this.place && !arrived)) return;
    sc.scrollTop = this.place === 'start' ? 0 : sc.scrollHeight;
    this.place = null;
  }
}
