import { randomInt } from "node:crypto";
import { expect, test, type Page } from "@playwright/test";
import { open, pickDate, STATE, uniquePhone } from "./helpers";

// Phase 3: booking from the board, walk-in queue, live updates. Needs a backend (E2E_DB=1).
test.skip(!process.env.E2E_DB, "needs the Supabase backend (E2E_DB=1)");
test.use({ storageState: STATE.reception });

/**
 * A Monday 1–8 weeks ahead as YYYY-MM-DD (demo doctors work Mon–Sat 10:00–13:00 and 14:00–18:00).
 * Random, so runs against a shared staging database don't fill one day's slots.
 */
function aMonday(): string {
  const d = new Date();
  d.setUTCDate(d.getUTCDate() + ((8 - d.getUTCDay()) % 7 || 7) + 7 * randomInt(0, 8));
  return d.toISOString().slice(0, 10);
}

async function newPatient(page: Page, name: string) {
  await open(page, "/patients/new");
  await page.getByLabel("Full name").fill(name);
  await page.getByLabel("Mobile number").fill(uniquePhone());
  await page.getByRole("button", { name: "Save patient" }).first().click();
  await expect(page.getByRole("heading", { level: 1 })).toHaveText(name, { timeout: 30_000 }); // staging is slow under load
}

async function pickPatient(page: Page, name: string) {
  await page.getByRole("dialog").getByRole("combobox", { name: "Patient" }).click();
  await page.getByPlaceholder("Name, phone or UHID…").fill(name);
  await page.getByRole("option", { name: new RegExp(name) }).click();
}

async function openBoard(page: Page, day: string) {
  await open(page, "/appointments");
  await pickDate(page, page.getByLabel("Day", { exact: true }), day);
}

test("book from the board; a second desk sees it live", async ({ page, browser }) => {
  const name = `E2E Board ${Date.now()}`;
  await newPatient(page, name);
  const day = aMonday();

  // A second receptionist watching the same day.
  const other = await browser.newContext({ storageState: STATE.reception });
  const watcher = await other.newPage();
  await openBoard(watcher, day);

  await openBoard(page, day);
  await page.getByRole("button", { name: /^Book .+ with Dr Priya/ }).first().click();
  await pickPatient(page, name);
  await page.getByRole("dialog").getByRole("button", { name: "Book", exact: true }).click();
  await expect(page.getByText(/Booked ✓/)).toBeVisible();

  await expect(watcher.getByText(name)).toBeVisible({ timeout: 15_000 }); // no reload
  await other.close();

  // The name on the board opens the patient file.
  await page.getByRole("link", { name, exact: true }).first().click();
  await expect(page).toHaveURL(/\/patients\/[0-9a-f-]{36}/);
  await expect(page.getByRole("heading", { name })).toBeVisible();
});

test("WhatsApp reminder goes through the clinic's WhatsApp, never the staff's own", async ({ page, context }) => {
  const name = `E2E Remind ${Date.now()}`;
  await newPatient(page, name);
  const day = aMonday();
  await openBoard(page, day);
  await page.getByRole("button", { name: /^Book .+ with Dr Priya/ }).first().click();
  await pickPatient(page, name);
  await page.getByRole("dialog").getByRole("button", { name: "Book", exact: true }).click();
  await expect(page.getByText(/Booked ✓/)).toBeVisible();

  let opened = 0;
  context.on("page", () => opened++);
  await context.route("https://wa.me/**", (route) => route.fulfill({ body: "wa.me" }));
  await page.getByRole("button", { name: `Actions for ${name}` }).click();
  const answer = page.waitForResponse((r) => r.url().includes("/rpc/wa_send_reminder"));
  await page.getByRole("menuitem", { name: "WhatsApp reminder" }).click();
  const res = await answer;
  const manual = res.ok() && ((await res.json()) as { manual?: boolean }).manual === true;
  if (manual) {
    // Only when this database has WhatsApp sending switched off (e.g. a local one): the text opens in WhatsApp.
    await expect(page.getByText("WhatsApp opened with the reminder ✓").first()).toBeVisible();
    return;
  }
  // Sent (template messages on), or a clear reason why not (switched off, or no reminder template).
  // "E2E …" records are never really messaged.
  await expect(
    page.getByText(/WhatsApp reminder sent ✓|Template messages are switched off|No approved reminder message/).first(),
  ).toBeVisible();
  expect(opened).toBe(0);
});

test("a walk-in without a free slot joins the queue", async ({ page }) => {
  const name = `E2E Walk-in ${Date.now()}`;
  await newPatient(page, name);
  await open(page, "/home");
  await page.getByRole("button", { name: "Walk-in", exact: true }).click();
  await pickPatient(page, name);
  await page.getByRole("button", { name: "Add walk-in" }).click();
  await expect(page.getByText(/Added to the queue — number \d+|Added to the current slot ✓/)).toBeVisible();
  await expect(page.getByText(name).first()).toBeVisible();
});

test("a booking can be confirmed from the patient file", async ({ page }) => {
  const name = `E2E Flow ${Date.now()}`;
  await newPatient(page, name);
  await page.getByRole("button", { name: "Book appointment" }).click();
  const dialog = page.getByRole("dialog");
  await dialog.getByRole("combobox", { name: "Doctor" }).click();
  await page.getByRole("option", { name: /Dr Arjun/ }).click();
  await pickDate(page, dialog.getByLabel("Day", { exact: true }), aMonday());
  await dialog.getByRole("radio").and(page.locator(":enabled")).first().click();
  await dialog.getByRole("button", { name: "Book", exact: true }).click();
  await expect(page.getByText(/Booked ✓/)).toBeVisible();
  await page.getByRole("tab", { name: "Care" }).click();
  await page.getByRole("tab", { name: "Visits & bookings" }).click();
  await expect(page.getByText("Waiting for confirmation")).toBeVisible();
  await page.getByRole("button", { name: `Actions for ${name}` }).click();
  await page.getByRole("menuitem", { name: "Mark confirmed" }).click();
  await expect(page.getByText("Confirmed ✓")).toBeVisible();
});
