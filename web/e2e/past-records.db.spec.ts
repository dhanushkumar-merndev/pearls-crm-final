import { expect, test, type Page } from "@playwright/test";
import { istDateString } from "@pearl/shared";
import { open, pickDate, pickTime, STATE, uniquePhone } from "./helpers";

// Phase 21b (owner 04/12/2026): a surgery already done is recorded on its past day; a treatment that
// started earlier has its sessions so far done. Needs a backend (E2E_DB=1).
test.skip(!process.env.E2E_DB, "needs the Supabase backend (E2E_DB=1)");
test.use({ storageState: STATE.reception });

const daysAgo = (n: number) => istDateString(new Date(Date.now() - n * 86_400_000));

async function newPatient(page: Page, name: string) {
  await open(page, "/patients/new");
  await page.getByLabel("Full name").fill(name);
  await page.getByLabel("Mobile number").fill(uniquePhone());
  await page.getByRole("button", { name: "Save patient" }).first().click();
  await expect(page.getByRole("heading", { level: 1 })).toHaveText(name, { timeout: 30_000 });
}

test("Already done: a surgery yesterday evening is saved as done on that day", async ({ page }) => {
  const name = `E2E Past ${Date.now()}`;
  await newPatient(page, name);
  await page.getByRole("button", { name: "Book appointment" }).first().click();
  const dialog = page.getByRole("dialog");
  await dialog.getByLabel("Already done (record a past visit or surgery)").check();

  // Nothing chosen: every problem is shown before anything is sent.
  await dialog.getByRole("button", { name: "Save as done" }).click();
  await expect(dialog.getByText("Please choose one.").first()).toBeVisible();

  await dialog.getByRole("combobox", { name: "Doctor" }).click();
  await page.getByPlaceholder("Type to search…").fill("Dr");
  await page.getByRole("option").first().click();
  await pickDate(page, dialog.getByLabel("Done on"), daysAgo(1));
  await pickTime(page, dialog.getByLabel("Time it started"), "19:00");
  await dialog.getByLabel("How long (minutes)").fill("90");
  await dialog.getByLabel("Type").click();
  await page.getByRole("option", { name: "Surgery" }).click();
  await dialog.getByRole("button", { name: "Save as done" }).click();
  await expect(page.getByText(/Saved as done ✓/)).toBeVisible();
  await expect(dialog).toHaveCount(0);
});

test("Start treatment on an earlier day: the sessions so far are done", async ({ page }) => {
  const name = `E2E PastTreat ${Date.now()}`;
  await newPatient(page, name);
  await page.getByRole("tab", { name: "Care" }).click();
  await page.getByRole("button", { name: "Start treatment" }).click();
  const dialog = page.getByRole("dialog");
  await dialog.getByLabel("Name on bills").fill("E2E PRP");
  await pickDate(page, dialog.getByLabel("Start date"), daysAgo(20));
  await expect(dialog.getByLabel("Sessions planned up to today are already done")).toBeChecked();
  await dialog.getByLabel("Sessions", { exact: true }).fill("3");
  await dialog.getByLabel("Days after start for each session").fill("0, 14");
  await dialog.getByRole("button", { name: "Start treatment" }).click();
  await expect(page.getByText("Treatment started ✓")).toBeVisible();
  await expect(page.getByText("2 of 3 done")).toBeVisible();

  // A later session planned for a past day: asked which day it was done.
  await page.getByRole("button", { name: "Start treatment" }).click();
  await dialog.getByLabel("Name on bills").fill("E2E Peel");
  await pickDate(page, dialog.getByLabel("Start date"), daysAgo(10));
  await dialog.getByLabel("Sessions planned up to today are already done").uncheck();
  await dialog.getByRole("button", { name: "Start treatment" }).click();
  await expect(page.getByText("Treatment started ✓").last()).toBeVisible();
  // The first treatment's session 1 is already done, so the only "Done" on a session 1 is the new one's.
  await page.getByRole("listitem").filter({ hasText: "Session 1" }).getByRole("button", { name: "Done", exact: true }).click();
  const ask = page.getByRole("dialog", { name: "Session 1 done on which day?" });
  await pickDate(page, ask.getByLabel("Done on"), daysAgo(9));
  await ask.getByRole("button", { name: "Done", exact: true }).click();
  await expect(page.getByText("1 of 1 done")).toBeVisible();
});
