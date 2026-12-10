import { expect, test } from "@playwright/test";
import { open, STATE } from "./helpers";

// Owner 10/12/2026 (screenshot of the sales sheet on a computer): the page scrolled sideways, the
// headings hid under the top bar, 6-digit Sl numbers were covered by the name column, and a gap was
// left under the grid. The grid now fills the rest of the screen and scrolls on its own.
test.skip(!process.env.E2E_DB, "needs the Supabase backend (E2E_DB=1)");
test.use({ storageState: STATE.admin, viewport: { width: 1600, height: 900 } });

test("sales sheet on a computer: fills the screen, page doesn't scroll, headings stay, Sl not covered", async ({ page }) => {
  await open(page, "/leads/sheet");
  const grid = page.getByRole("region", { name: /sheet/i });
  await expect(page.getByTestId("leads-sheet").locator("[data-lead]").first()).toBeVisible();
  await page.waitForTimeout(300); // the grid's height is measured after the first paint

  const size = await page.evaluate(() => ({
    sw: document.documentElement.scrollWidth,
    cw: document.documentElement.clientWidth,
    sh: document.documentElement.scrollHeight,
    vh: window.innerHeight,
  }));
  expect(size.sw, "no sideways page scroll").toBeLessThanOrEqual(size.cw + 1);
  expect(size.sh, "the page itself needs no scrolling").toBeLessThanOrEqual(size.vh + 1);
  await expect(page.getByRole("button", { name: /Next/ })).toBeInViewport();

  // Sl number column ends where the (also pinned) name column starts.
  const [sl, name] = await page.evaluate(() => {
    const tds = document.querySelectorAll<HTMLElement>("[data-lead] td");
    return [tds[0]?.getBoundingClientRect().right ?? 0, tds[1]?.getBoundingClientRect().left ?? 0];
  });
  expect(sl).toBeLessThanOrEqual(name + 0.5);

  // Scrolled down inside the grid, the headings are still on screen.
  await grid.evaluate((el) => el.scrollBy(0, 2000));
  await expect(page.getByRole("columnheader", { name: "Patient name" })).toBeInViewport();
});
