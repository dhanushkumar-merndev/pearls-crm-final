import { expect, test, type Page } from "@playwright/test";
import { open, STATE, uniquePhone, newBill } from "./helpers";

// Owner 09/12/2026: "Original or Duplicate — I need to be able to change it" on the printed bill.
test.skip(!process.env.E2E_DB, "needs the Supabase backend (E2E_DB=1)");
test.use({ storageState: STATE.reception });

async function newPatient(page: Page, name: string) {
  await open(page, "/patients/new");
  await page.getByLabel("Full name").fill(name);
  await page.getByLabel("Mobile number").fill(uniquePhone());
  await page.getByRole("button", { name: "Save patient" }).first().click();
  await expect(page.getByRole("heading", { level: 1 })).toHaveText(name, { timeout: 30_000 });
}

test("the print page switches the paper between Original and Duplicate", async ({ page }) => {
  test.setTimeout(90_000);
  await newPatient(page, `E2E PrintCopy ${Date.now()}`);
  await page.getByRole("tab", { name: "Bills", exact: true }).click();
  await newBill(page, "New surgery bill");
  await expect(page).toHaveURL(/\/bills\/[0-9a-f-]{36}$/);
  const billId = /\/bills\/([0-9a-f-]{36})/.exec(page.url())?.[1] ?? "";
  await page.getByRole("combobox", { name: "Service or item" }).first().click();
  await page.getByPlaceholder("Type to search…").fill("Consultation");
  await page.getByRole("option", { name: /^Consultation/ }).first().click();
  await page.getByLabel("Rate", { exact: true }).first().fill("500");
  await page.getByRole("button", { name: "Finalize bill" }).click();
  const dialog = page.getByRole("dialog");
  await dialog.getByLabel("Amount", { exact: true }).first().fill("");
  await dialog.getByRole("button", { name: /^Nothing paid now/ }).click();
  await expect(page.getByText(/^Bill .+ finalized$/)).toBeVisible();

  await page.goto(`/print/bill/${billId}`);
  const copy = page.locator(".bill-ref .copy");
  await expect(copy).toHaveText("Original"); // first print
  const choice = page.getByRole("group", { name: "Print as" });
  await expect(choice.getByRole("button", { name: "Original" })).toHaveAttribute("aria-pressed", "true");
  await choice.getByRole("button", { name: "Duplicate" }).click();
  await expect(copy).toHaveText("Duplicate");

  await page.reload(); // second print: Duplicate by itself, and can go back to Original
  await expect(copy).toHaveText("Duplicate");
  await choice.getByRole("button", { name: "Original" }).click();
  await expect(copy).toHaveText("Original");
});
