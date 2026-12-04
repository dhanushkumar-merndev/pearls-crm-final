import { expect, test } from "@playwright/test";
import { newBill, open, pickDate, STATE, uniquePhone } from "./helpers";

// Phase 21e (owner 04/12/2026): reception changes a finalized bill — lines and its date — with a
// reason; the number stays. Needs a backend (E2E_DB=1).
test.skip(!process.env.E2E_DB, "needs the Supabase backend (E2E_DB=1)");
test.use({ storageState: STATE.reception });

test("reception edits a finalized surgery bill: new rate and an earlier date, same number", async ({ page }) => {
  const iso = (d: Date) => new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Kolkata" }).format(d);
  const today = iso(new Date());
  const earlier = iso(new Date(Date.parse(`${today}T12:00:00+05:30`) - 5 * 86_400_000));
  const name = `E2E Edit ${Date.now()}`;
  await open(page, "/patients/new");
  await page.getByLabel("Full name").fill(name);
  await page.getByLabel("Mobile number").fill(uniquePhone());
  await page.getByRole("button", { name: "Save patient" }).first().click();
  await expect(page.getByRole("heading", { level: 1 })).toHaveText(name);
  await page.getByRole("tab", { name: "Bills", exact: true }).click();
  await newBill(page, "New surgery bill");
  await page.getByRole("combobox", { name: "Service or item" }).first().click();
  await page.getByPlaceholder("Type to search…").fill("Consultation");
  await page.getByRole("option", { name: /^Consultation/ }).first().click();
  await page.getByLabel("Rate", { exact: true }).first().fill("1000");
  await page.getByRole("button", { name: "Finalize bill" }).click();
  const pay = page.getByRole("dialog");
  await pay.getByRole("combobox", { name: "Mode" }).first().click();
  await page.getByRole("option", { name: "Cash", exact: true }).click();
  await pay.getByLabel("Amount", { exact: true }).first().fill("500");
  await pay.getByRole("button", { name: /^Part paid/ }).click();
  await expect(page.getByText("Finalized", { exact: true })).toBeVisible();
  const heading = await page.getByRole("heading", { level: 1 }).textContent();

  await page.getByRole("button", { name: "Edit", exact: true }).click();
  await page.getByLabel("Rate", { exact: true }).first().fill("800");
  await pickDate(page, page.getByLabel("Bill date"), earlier);
  await page.getByRole("button", { name: "Save change" }).click();
  await expect(page.getByLabel("Reason for the change")).toHaveAttribute("aria-invalid", "true");
  await page.getByLabel("Reason for the change").fill("E2E discount agreed later");
  await page.getByRole("button", { name: "Save change" }).click();
  await expect(page.getByText("Bill changed — the old version is kept").first()).toBeVisible();
  await expect(page.getByRole("heading", { level: 1 })).toHaveText(heading!);
  await expect(page.getByText("₹800.00").first()).toBeVisible();
  await expect(page.getByText(new RegExp(`${name} · .* · ${earlier.split("-").reverse().join("/")}`))).toBeVisible();
});
