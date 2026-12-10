import { expect, test } from "@playwright/test";
import { open, STATE } from "./helpers";

// Owner 10/12/2026: the reminder only to bookings not confirmed yet, a second one when they still
// don't reply (hours set in admin), and a thank-you when they reply YES (text set in admin).
// The sending rules are checked in pgTAP 57_reminders; these are the admin's boxes.
test.skip(!process.env.E2E_DB, "needs the Supabase backend (E2E_DB=1)");
test.use({ storageState: STATE.admin });

test("Settings → Appointments: second reminder 12 h by default, must come after the first", async ({ page }) => {
  await open(page, "/admin/settings");
  const second = page.getByLabel("Second reminder if no reply (hours before, 0 = off)");
  await expect(second).toHaveValue("12");
  await second.fill("30");
  await page.locator("form").filter({ has: second }).getByRole("button", { name: "Save" }).click();
  await expect(page.getByText("Must be fewer hours than the first reminder.")).toBeVisible();
  await expect(second).toHaveAttribute("aria-invalid", "true");
});

test("WhatsApp: thank them when they reply YES, with the admin's own text", async ({ page }) => {
  await open(page, "/admin/whatsapp");
  const on = page.getByRole("checkbox", { name: "Thank them when they reply YES" });
  await expect(on).toBeChecked();
  const text = page.getByLabel("Thank-you text");
  await expect(text).toBeVisible();
  await expect(page.getByText(/\{name\}, \{date\}, \{time\}, \{doctor\} and \{clinic\} are filled in/)).toBeVisible();
  await on.uncheck();
  await expect(text).toBeHidden();
});
