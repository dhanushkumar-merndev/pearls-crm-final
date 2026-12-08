import { expect, test, type Page } from "@playwright/test";
import { choose, open, sessionAction, STATE, uniquePhone } from "./helpers";

// Owner 05/12/2026: Care has tabs like Bills, and "Make bill" on a treatment makes its Surgery bill
// already filled (name, price, doctor, GST); Finalize uses the money already taken for it.
test.skip(!process.env.E2E_DB, "needs the Supabase backend (E2E_DB=1)");
test.use({ storageState: STATE.reception });

async function newPatientOnCare(page: Page) {
  const name = `E2E CareBill ${Date.now()}`;
  await open(page, "/patients/new");
  await page.getByLabel("Full name").fill(name);
  await page.getByLabel("Mobile number").fill(uniquePhone());
  await page.getByRole("button", { name: "Save patient" }).first().click();
  await expect(page.getByRole("heading", { level: 1 })).toHaveText(name, { timeout: 30_000 });
  await page.getByRole("tab", { name: "Care" }).click();
}

async function startTreatment(page: Page, name: string, price: string, extra?: (d: ReturnType<Page["getByRole"]>) => Promise<void>) {
  await page.getByRole("button", { name: "Start treatment" }).click();
  const d = page.getByRole("dialog");
  await d.getByLabel("Name on bills").fill(name);
  await d.getByLabel("Price", { exact: true }).fill(price);
  if (extra) await extra(d);
  await d.getByRole("button", { name: "Start treatment" }).click();
  await expect(page.getByText("Treatment started ✓").first()).toBeVisible();
}

test("package: Make bill fills the bill, Finalize uses the advance, then the card says Fully billed", async ({ page }) => {
  await newPatientOnCare(page);
  await expect(page.getByRole("tab", { name: "Treatments & surgeries" })).toHaveAttribute("aria-selected", "true");
  await startTreatment(page, "E2E Abdominoplasty", "30000", (d) => d.getByLabel("Agreed price (Amount finalised)").fill("25000"));
  const card = page.getByTestId("treatment-card");
  await expect(card.getByTestId("treatment-money")).toContainText("Agreed₹25,000.00");

  // ₹5,000 taken in advance for the treatment.
  await card.getByRole("button", { name: "Receive payment" }).click();
  const pay = page.getByRole("dialog");
  await choose(page, pay.getByRole("combobox", { name: "Mode" }), "Cash");
  await pay.getByLabel("Amount", { exact: true }).fill("5000");
  await pay.getByRole("button", { name: /^Save receipt/ }).click();
  await expect(card.getByTestId("treatment-money")).toContainText("Paid₹5,000.00");

  // One click: the bill opens already filled.
  await card.getByRole("button", { name: "Make bill" }).click();
  await expect(page).toHaveURL(/\/bills\/[0-9a-f-]{36}\?back=/);
  await expect(page.getByLabel("Description", { exact: true }).first()).toHaveValue("E2E Abdominoplasty");
  await expect(page.getByLabel("Rate", { exact: true }).first()).toHaveValue(/25,?000/);

  // Back on Care, the button opens the same draft instead of making another.
  await page.getByRole("link", { name: /^Back/ }).first().click();
  await expect(card.getByRole("button", { name: "Open bill" })).toBeVisible();
  await card.getByRole("button", { name: "Open bill" }).click();
  await expect(page.getByLabel("Description", { exact: true }).first()).toHaveValue("E2E Abdominoplasty");

  // Finalize: the ₹5,000 advance is already filled in; the rest by UPI.
  await page.getByRole("button", { name: "Finalize bill" }).click();
  const fin = page.getByRole("dialog");
  await expect(fin.getByLabel("Use advance")).toHaveValue(/5,?000/);
  await choose(page, fin.getByRole("combobox", { name: "Mode" }).first(), "UPI");
  await fin.getByRole("button", { name: "Fully paid" }).click();
  await expect(page.getByText("Finalized", { exact: true })).toBeVisible();

  await page.getByRole("link", { name: /^Back/ }).first().click();
  await expect(card.getByRole("button", { name: "Fully billed" })).toBeDisabled();
  await expect(card.getByTestId("treatment-money")).toContainText("Due₹0.00");
});

test("per session: Make bill puts the done sessions on one line; More holds the other session actions", async ({ page }) => {
  await newPatientOnCare(page);
  await startTreatment(page, "E2E Peel", "2000", async (d) => {
    await d.getByLabel("Sessions").fill("3");
    await choose(page, d.getByLabel("Pricing"), "Price per session");
  });
  const card = page.getByTestId("treatment-card");
  await expect(card.getByRole("button", { name: "Fully billed" })).toBeDisabled(); // nothing done yet
  await sessionAction(page, card, 1, "Done");
  await sessionAction(page, card, 2, "Done");
  await card.getByRole("button", { name: "Make bill" }).click();
  await expect(page).toHaveURL(/\/bills\/[0-9a-f-]{36}/);
  await expect(page.getByLabel("Description", { exact: true }).first()).toHaveValue("E2E Peel");
  await expect(page.getByLabel("Qty", { exact: true }).first()).toHaveValue("2");
});

test("Care tabs: IP stays and Visits & bookings each have their own tab", async ({ page }) => {
  await newPatientOnCare(page);
  await page.getByRole("tab", { name: "IP stays" }).click();
  await expect(page).toHaveURL(/[?&]care=stays/);
  await expect(page.getByRole("button", { name: "Admit", exact: true })).toBeVisible();
  await page.getByRole("tab", { name: "Visits & bookings" }).click();
  await expect(page).toHaveURL(/[?&]care=visits/);
});
