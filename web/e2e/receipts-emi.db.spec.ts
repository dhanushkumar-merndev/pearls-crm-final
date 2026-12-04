import { expect, test, type Page } from "@playwright/test";
import { choose, open, STATE, uniquePhone } from "./helpers";

// Phase 21c (owner 04/12/2026): receive payment for a treatment by EMI with the owner's numbers —
// agreed ₹1,00,000, EMI approved ₹60,000, down payment ₹10,000 → finance pays ₹50,000, remaining
// ₹40,000 — then the finance company's money, the remaining in two modes, and the prints.
test.skip(!process.env.E2E_DB, "needs the Supabase backend (E2E_DB=1)");
test.use({ storageState: STATE.reception });

async function newPatient(page: Page, name: string) {
  await open(page, "/patients/new");
  await page.getByLabel("Full name").fill(name);
  await page.getByLabel("Mobile number").fill(uniquePhone());
  await page.getByRole("button", { name: "Save patient" }).first().click();
  await expect(page.getByRole("heading", { level: 1 })).toHaveText(name, { timeout: 30_000 });
}

test("EMI: approved 60,000, down 10,000 → finance 50,000, remaining 40,000; receipts print one by one or all", async ({ page }) => {
  await newPatient(page, `E2E EMI ${Date.now()}`);
  await page.getByRole("tab", { name: "Care" }).click();
  await page.getByRole("button", { name: "Start treatment" }).click();
  const start = page.getByRole("dialog");
  await start.getByLabel("Name on bills").fill("E2E Rhinoplasty");
  await start.getByLabel("Price", { exact: true }).fill("120000");
  await start.getByLabel("Agreed price (Amount finalised)").fill("100000");
  await start.getByRole("button", { name: "Start treatment" }).click();
  await expect(page.getByText("Treatment started ✓")).toBeVisible();

  await page.getByRole("button", { name: "Receive payment" }).click();
  const pay = page.getByRole("dialog");
  await expect(pay.getByTestId("payment-treatment-money")).toContainText("Agreed ₹1,00,000.00");
  await pay.getByLabel("Paying by EMI (loan from a finance company)").check();
  const emi = pay.getByTestId("emi-box");

  // Checked before saving: finance company and approved amount; approved over agreed is refused.
  await pay.getByRole("button", { name: /^Save receipt/ }).click();
  await expect(emi.getByLabel("Finance company", { exact: true })).toHaveAttribute("aria-invalid", "true");
  await emi.getByLabel("Finance company", { exact: true }).fill("Bajaj Finserv");
  await emi.getByLabel("EMI approved amount", { exact: true }).fill("150000");
  await pay.getByRole("button", { name: /^Save receipt/ }).click();
  await expect(emi.getByText("More than the agreed amount of the treatment")).toBeVisible();

  await emi.getByLabel("EMI approved amount", { exact: true }).fill("60000");
  await emi.getByLabel("Down payment", { exact: true }).fill("10000");
  await expect(pay.getByTestId("emi-sums")).toContainText("Finance company pays₹50,000.00");
  await expect(pay.getByTestId("emi-sums")).toContainText("Remaining (agreed − approved)₹40,000.00");
  await choose(page, pay.getByRole("combobox", { name: "Mode" }).first(), "UPI");
  await expect(pay.getByLabel("Amount", { exact: true }).first()).toHaveValue(/10,?000/);
  await pay.getByLabel("Reference", { exact: true }).first().fill("UPI-E2E-1");
  await pay.getByRole("button", { name: /^Save receipt/ }).click();
  await expect(page.getByText("Receipt of ₹10,000.00 saved").first()).toBeVisible();
  await expect(page.getByTestId("treatment-emi")).toContainText("finance pays ₹50,000.00");
  await expect(page.getByTestId("treatment-emi")).toContainText("remaining ₹40,000.00");
  await expect(page.getByTestId("treatment-emi")).toContainText("₹50,000.00 still to come from finance");

  // The remaining 40,000: cash + card.
  await page.getByRole("button", { name: "Receive payment" }).click();
  await expect(pay.getByLabel("Paying by EMI (loan from a finance company)")).toHaveCount(0); // one plan per treatment
  await choose(page, pay.getByRole("combobox", { name: "Mode" }).first(), "Cash");
  await pay.getByLabel("Amount", { exact: true }).first().fill("20000");
  await pay.getByRole("button", { name: "Add another mode" }).click();
  await choose(page, pay.getByRole("combobox", { name: "Mode" }).nth(1), "Card");
  await pay.getByLabel("Amount", { exact: true }).nth(1).fill("20000");
  await pay.getByRole("button", { name: "Save receipt — ₹40,000.00" }).click();
  await expect(page.getByText("Receipt of ₹40,000.00 saved").first()).toBeVisible();

  // Bills tab: the finance company's money arrives.
  await page.getByRole("tab", { name: "Bills", exact: true }).click();
  const receipts = page.getByTestId("receipts");
  await expect(receipts.getByText("EMI Bajaj Finserv: approved ₹60,000.00, down payment ₹10,000.00")).toBeVisible();
  await receipts.getByRole("button", { name: "Finance received" }).click();
  const fin = page.getByRole("dialog");
  await expect(fin.getByLabel("Amount", { exact: true })).toHaveValue(/50,?000/);
  await fin.getByLabel("Reference", { exact: true }).fill("NEFT-E2E");
  await fin.getByRole("button", { name: "Save finance payment" }).click();
  await expect(page.getByText("Finance payment of ₹50,000.00 saved").first()).toBeVisible();
  await expect(receipts.getByRole("button", { name: "Finance received" })).toHaveCount(0);

  // One receipt printed.
  const href = await receipts.getByRole("link", { name: /^Print receipt RCPT/ }).last().getAttribute("href");
  await page.goto(href!);
  await expect(page.getByText("Payment receipt (EMI)")).toBeVisible();
  await expect(page.getByTestId("print-emi")).toContainText("Finance company pays");
  await expect(page.getByTestId("print-emi")).toContainText("₹50,000.00");
  await expect(page.getByText("UPI-E2E-1")).toBeVisible();
  await page.goBack();

  // All receipts of the treatment on one page: 10,000 + 40,000 + 50,000 received, nothing due.
  await page.getByRole("tab", { name: "Care" }).click();
  const all = await page.getByRole("link", { name: "All receipts" }).getAttribute("href");
  await page.goto(all!);
  await expect(page.getByTestId("all-receipts").locator("tbody tr")).toHaveCount(3);
  await expect(page.getByText("₹1,00,000.00").first()).toBeVisible();
  await expect(page.locator(".totals .due")).toContainText("₹0.00");
});
