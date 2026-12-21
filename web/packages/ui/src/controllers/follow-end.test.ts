// Following the end of a list that grows: the reader at its end sees what arrives;
// the reader who scrolled up stays where they are.
import { describe, expect, it } from 'vitest';
import type { ReactiveController, ReactiveControllerHost } from 'lit';
import { FollowEndController } from './follow-end.js';

/** A host that keeps its controllers, and a scroller of the sizes given. */
function setup(top: number, height: number, client = 400) {
  const controllers: ReactiveController[] = [];
  const host = {
    addController: (c: ReactiveController) => controllers.push(c),
    removeController: () => {},
    requestUpdate: () => {},
    updateComplete: Promise.resolve(true),
  } satisfies ReactiveControllerHost;
  const box = { scrollTop: top, scrollHeight: height, clientHeight: client };
  const follow = new FollowEndController(host, () => box as unknown as HTMLElement);
  /** One update of the host, which makes the list `grown` tall. */
  const update = (grown = box.scrollHeight) => {
    follow.hostUpdate();
    box.scrollHeight = grown;
    follow.hostUpdated();
  };
  return { follow, box, update, controllers };
}

describe('FollowEndController', () => {
  it('keeps the end in view as rows arrive while the reader is at the end', () => {
    const { follow, box, update, controllers } = setup(600, 1000);
    expect(controllers).toEqual([follow]);
    follow.arrive();
    update(1200);
    expect(box.scrollTop).toBe(1200);
  });

  it('leaves the reader where they are once they scrolled up, and follows again back at the end', () => {
    const { follow, box, update } = setup(100, 1000);
    follow.arrive();
    update(1200);
    expect(box.scrollTop).toBe(100);
    box.scrollTop = 790; // within a few pixels of the end
    follow.arrive();
    update(1400);
    expect(box.scrollTop).toBe(1400);
  });

  it('moves nothing on an update that adds nothing, and shows the start or the end when asked', () => {
    const { follow, box, update } = setup(600, 1000);
    update(1300); // a value the reader opened at the end
    expect(box.scrollTop).toBe(600);
    follow.show('start');
    update();
    expect(box.scrollTop).toBe(0);
    follow.show('end');
    update();
    expect(box.scrollTop).toBe(1300);
  });
});
