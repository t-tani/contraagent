// The monitor's page once its live feed has replayed. The feed is a stream
// (EventSource), which Playwright's `networkidle` does not wait for: the rows, the
// counts and the problems keep arriving after it.
import { expect, type Page } from '@playwright/test';

/**
 * Resolves once the feed of the run the monitor shows has replayed: the run's state in its
 * header is marked ready (`data-ready`), and its tooltip counts the run's tasks. `scope` is
 * the monitor's element when the page holds more than one.
 */
export async function feedReady(page: Page, scope = 'ca-monitor'): Promise<void> {
  await expect(page.locator(`${scope} header .runbtn .rs[data-ready]`)).toHaveCount(1);
}
