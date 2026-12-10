import { expect, test } from "@playwright/test";
import { open, rpcAs, STATE } from "./helpers";

// Owner 09/12/2026: "I sent hi on WhatsApp, no notification". The alert was saved and the computer
// pop-up sent, but a computer pop-up is held back while the CRM is in front and the ding needs a click
// first, so nothing showed. Now a new alert also pops up inside the page, with Open.
test.skip(!process.env.E2E_DB, "needs the Supabase backend (E2E_DB=1)");

// The sales manager: push.db.spec sends reception's test pop-ups, and push_test allows one in 20 s.
test.describe("manager", () => {
  test.use({ storageState: STATE.manager });
  test("a new alert pops up inside the page; Open goes to it", async ({ page }) => {
    await open(page, "/home");
    await expect(page.getByRole("button", { name: /^Notifications:/ })).toBeVisible();
    await page.waitForTimeout(2_000); // the live feed is listening
    await rpcAs(page, "push_test", {});
    const toast = page.locator("[data-sonner-toast]").filter({ hasText: "Test notification" });
    await expect(toast).toBeVisible({ timeout: 15_000 });
    await expect(toast).toContainText("Pop-ups work on this computer.");
    await toast.getByRole("button", { name: "Open" }).click();
    await expect(page).toHaveURL(/\/notifications$/);
  });
});

// Owner 09/12/2026: the Care tabs showed no line under the chosen tab (Bills did). The line is drawn
// inside the tab bar now, so the bar's sideways scrolling can never cut it off.
test.describe("reception", () => {
  test.use({ storageState: STATE.reception });
  test("the chosen tab's line sits inside the tab bar", async ({ page }) => {
    await open(page, "/bills");
    const list = page.getByRole("tablist", { name: "Billing sections" });
    const active = list.getByRole("tab", { selected: true });
    const [lb, ab] = [await list.boundingBox(), await active.boundingBox()];
    expect(lb && ab && ab.y + ab.height <= lb.y + lb.height + 0.01).toBe(true);
    expect(await active.evaluate((el) => getComputedStyle(el).borderBottomColor)).not.toBe(
      "rgba(0, 0, 0, 0)",
    );
  });
});
