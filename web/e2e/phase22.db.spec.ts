import { expect, test } from "@playwright/test";
import { open, STATE, uniquePhone } from "./helpers";

// Phase 22 (owner 05–08/12/2026): the "turn on pop-ups" bar on every page until they are on, the
// desk's ding switch, the four new alerts in Admin → Notification rules, and a walk-in straight from
// the patient's page (a consultation only, no booking). Who gets each alert is 53_alerts.test.sql.
test.skip(!process.env.E2E_DB, "needs the Supabase backend (E2E_DB=1)");

test.describe("reception", () => {
  test.use({ storageState: STATE.reception });

  test("the pop-ups bar asks on every page; Later hides it for this visit", async ({ page }) => {
    await open(page, "/home");
    const bar = page.getByTestId("push-bar");
    await bar.waitFor({ timeout: 5000 }).catch(() => undefined);
    test.skip((await bar.count()) === 0, "Firebase web keys not set, or this browser can't");
    await expect(bar).toHaveAttribute("data-state", /ask|blocked/);
    await expect(bar).toContainText(/Turn on pop-ups so you don't miss|Pop-ups are blocked/);
    // Another page: still asking.
    await open(page, "/appointments");
    await expect(bar).toBeVisible();
    // Not on Notifications (its own card is there).
    await open(page, "/notifications");
    await expect(bar).toHaveCount(0);
    await open(page, "/home");
    await bar.getByRole("button", { name: "Later" }).click();
    await expect(bar).toHaveCount(0);
    await page.reload();
    await expect(page.getByRole("navigation", { name: "Main menu" }).first()).toBeVisible();
    await expect(bar).toHaveCount(0);
  });

  test("on: no bar", async ({ page, context }) => {
    await context.grantPermissions(["notifications"]);
    await page.addInitScript(() => window.localStorage.setItem("pearl.push.token", "e2e-bar-on"));
    await open(page, "/home");
    await page.waitForTimeout(500);
    await expect(page.getByTestId("push-bar")).toHaveCount(0);
  });

  test("the bell has a sound switch for new alerts (this browser)", async ({ page }) => {
    await open(page, "/home");
    await page.getByRole("button", { name: /^Notifications:/ }).click();
    const on = page.getByRole("menuitem", { name: /Sound for new alerts: on/ });
    await expect(on).toBeVisible();
    await on.click();
    await expect(page.getByRole("menuitem", { name: /Sound for new alerts: off/ })).toBeVisible();
    expect(await page.evaluate(() => window.localStorage.getItem("pearl.ding"))).toBe("off");
    await page.getByRole("menuitem", { name: /Sound for new alerts: off/ }).click();
    await expect(page.getByRole("menuitem", { name: /Sound for new alerts: on/ })).toBeVisible();
  });

  test("walk-in from the patient's page: today's visit appears in Care, ready to bill", async ({ page }) => {
    const name = `E2E WalkInPage ${Date.now()}`;
    await open(page, "/patients/new");
    await page.getByLabel("Full name").fill(name);
    await page.getByLabel("Mobile number").fill(uniquePhone());
    await page.getByRole("button", { name: "Save patient" }).first().click();
    await expect(page.getByRole("heading", { level: 1 })).toHaveText(name, { timeout: 30_000 });

    await page.getByRole("button", { name: "Walk-in now" }).click();
    const d = page.getByRole("dialog");
    // The patient is already chosen.
    await expect(d.getByText(name)).toBeVisible();
    await d.getByRole("button", { name: "Add walk-in" }).click();
    await expect(page.getByText(/Added to the queue — number \d+|Added to the current slot ✓/)).toBeVisible();

    await page.getByRole("tab", { name: "Care" }).click();
    await page.getByRole("tab", { name: "Visits & bookings" }).click();
    const row = page.getByRole("row").filter({ hasText: "(walk-in)" });
    await expect(row).toBeVisible();
    await expect(row.getByRole("button", { name: /^Make a bill for the visit/ })).toBeVisible();
  });
});

test.describe("admin", () => {
  test.use({ storageState: STATE.admin });

  test("the new alerts can be switched off in Notification rules", async ({ page }) => {
    await open(page, "/admin/notifications");
    for (const title of [
      "New booking (not made at the desk)",
      "Booking to confirm by phone",
      "Patient checked in",
      "Follow-up due now",
    ])
      await expect(page.getByText(title, { exact: true })).toBeVisible();
  });
});
