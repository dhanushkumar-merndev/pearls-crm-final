import { expect, test } from "@playwright/test";
import { choose, open, STATE, uniquePhone } from "./helpers";

// Owner 14/12/2026 ("finalise bill no emi why … they can add but show a warning"): the Finalize window
// can start the treatment's EMI plan, with a warning that a NEW plan is being made. Owner's numbers:
// agreed ₹1,00,000, approved ₹60,000, down ₹10,000 by UPI, finance already paid; ₹5,000 advance from before.
test.skip(!process.env.E2E_DB, "needs the Supabase backend (E2E_DB=1)");
test.use({ storageState: STATE.reception });

test("Finalize with EMI: warning, plan checks, the EMI money goes into Use advance, bill fully paid", async ({ page }) => {
  const name = `E2E FinEMI ${Date.now()}`;
  await open(page, "/patients/new");
  await page.getByLabel("Full name").fill(name);
  await page.getByLabel("Mobile number").fill(uniquePhone());
  await page.getByRole("button", { name: "Save patient" }).first().click();
  await expect(page.getByRole("heading", { level: 1 })).toHaveText(name, { timeout: 30_000 });
  await page.getByRole("tab", { name: "Care" }).click();
  await page.getByRole("button", { name: "Start treatment" }).click();
  const start = page.getByRole("dialog");
  await start.getByLabel("Name on bills").fill("E2E Rhinoplasty");
  await start.getByLabel("Price", { exact: true }).fill("100000");
  await start.getByLabel("Agreed price (Amount finalised)").fill("100000");
  await start.getByRole("button", { name: "Start treatment" }).click();
  await expect(page.getByText("Treatment started ✓").first()).toBeVisible();
  const card = page.getByTestId("treatment-card");

  // ₹5,000 advance taken earlier (not EMI).
  await card.getByRole("button", { name: "Receive payment" }).click();
  const pay = page.getByRole("dialog");
  await choose(page, pay.getByRole("combobox", { name: "Mode" }), "Cash");
  await pay.getByLabel("Amount", { exact: true }).fill("5000");
  await pay.getByRole("button", { name: /^Save receipt/ }).click();
  await expect(card.getByTestId("treatment-money")).toContainText("Paid₹5,000.00");

  await card.getByRole("button", { name: "Make bill" }).click();
  await expect(page).toHaveURL(/\/bills\/[0-9a-f-]{36}\?back=/);
  await page.getByRole("button", { name: "Finalize bill" }).click();
  const fin = page.getByRole("dialog");
  await expect(fin.getByLabel("Use advance")).toHaveValue(/5,?000/);

  // Tick EMI: the warning says a new plan is made and points at the advance already there.
  await fin.getByLabel("Paying by EMI (loan from a finance company)").check();
  const warn = fin.getByTestId("finalize-emi-warning");
  await expect(warn).toContainText("A new EMI plan will be made for E2E Rhinoplasty");
  await expect(warn).toContainText("already has ₹5,000.00 advance");

  // Checked before anything is sent.
  await fin.getByRole("button", { name: /^(Fully paid|Finalize)/ }).click();
  const box = fin.getByTestId("finalize-emi-box");
  await expect(box.getByLabel("Finance company", { exact: true })).toHaveAttribute("aria-invalid", "true");
  await box.getByLabel("Finance company", { exact: true }).fill("Bajaj Finserv");
  await box.getByLabel("EMI approved amount", { exact: true }).fill("150000");
  await fin.getByRole("button", { name: /^(Fully paid|Finalize)/ }).click();
  await expect(box.getByText("More than the agreed amount of the treatment")).toBeVisible();

  await box.getByLabel("EMI approved amount", { exact: true }).fill("60000");
  await box.getByLabel("Down payment", { exact: true }).fill("10000");
  await box.getByLabel("The finance company has already paid its amount").check();
  const sums = fin.getByTestId("finalize-emi-sums");
  await expect(sums).toContainText("Finance company pays₹50,000.00");
  await expect(sums).toContainText("EMI money now → advance₹60,000.00");
  // ₹5,000 + ₹60,000 advance used; ₹35,000 left for the counter.
  await expect(fin.getByLabel("Use advance")).toHaveValue(/65,?000/);
  const downRows = fin.getByTestId("finalize-emi-down-rows");
  await choose(page, downRows.getByRole("combobox", { name: "Mode" }), "UPI");
  const counterMode = fin.getByRole("combobox", { name: "Mode" }).last();
  await choose(page, counterMode, "Cash");
  await fin.getByRole("button", { name: "Fully paid" }).click();
  await expect(page.getByText("Finalized", { exact: true })).toBeVisible();

  // Care: one EMI plan, nothing due, nothing still to come from finance.
  await page.getByRole("link", { name: /^Back/ }).first().click();
  await expect(page.getByTestId("treatment-emi")).toContainText("Bajaj Finserv");
  await expect(card.getByTestId("treatment-money")).toContainText("Due₹0.00");
});
