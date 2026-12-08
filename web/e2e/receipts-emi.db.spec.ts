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
  // The down payment's row appears by itself: only its mode is chosen (owner 05/12/2026).
  const downRows = pay.getByTestId("emi-down-rows");
  await expect(downRows).toContainText("Down payment — ₹10,000.00");
  await expect(downRows.getByLabel("Amount", { exact: true })).toHaveValue(/10,?000/);
  await pay.getByRole("button", { name: /^Save receipt/ }).click();
  await expect(downRows.getByRole("combobox", { name: "Mode" })).toHaveAttribute("aria-invalid", "true");
  await choose(page, downRows.getByRole("combobox", { name: "Mode" }), "UPI");
  await pay.getByLabel("Reference", { exact: true }).first().fill("UPI-E2E-1");
  await pay.getByRole("button", { name: /^Save receipt/ }).click();
  await expect(page.getByText("Receipt of ₹10,000.00 saved").first()).toBeVisible();
  await expect(page.getByTestId("treatment-emi")).toContainText("finance pays ₹50,000.00");
  await expect(page.getByTestId("treatment-emi")).toContainText("remaining ₹40,000.00");
  await expect(page.getByTestId("treatment-emi")).toContainText("₹50,000.00 still to come from finance");
  // The treatment card lists its money with the receipt.
  await page.getByRole("button", { name: "Show payments" }).click();
  await expect(page.getByTestId("treatment-payments").getByRole("row").filter({ hasText: "EMI down payment" })).toContainText("₹10,000.00");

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
  await page.getByRole("tab", { name: "Payments", exact: true }).click();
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
  await page.getByTestId("treatment-card").getByRole("button", { name: "More", exact: true }).click();
  const all = await page.getByRole("menuitem", { name: "All receipts" }).getAttribute("href");
  await page.goto(all!);
  await expect(page.getByTestId("all-receipts").locator("tbody tr")).toHaveCount(3);
  await expect(page.getByText("₹1,00,000.00").first()).toBeVisible();
  await expect(page.locator(".totals .due")).toContainText("₹0.00");
});

// Owner 05/12/2026: approved ₹12,000 with ₹2,000 down → the down payment's row appears by itself (split
// cash + UPI here), the remaining ₹8,000 paid now by UPI — all on one receipt. Payments sit in their own
// tab, linked to the treatment; a refund can say which treatment it comes from.
test("EMI down payment split over modes + remaining now on one receipt; payments linked to the treatment", async ({ page }) => {
  await newPatient(page, `E2E EMI2 ${Date.now()}`);
  await page.getByRole("tab", { name: "Care" }).click();
  await page.getByRole("button", { name: "Start treatment" }).click();
  const start = page.getByRole("dialog");
  await start.getByLabel("Name on bills").fill("E2E Laser");
  await start.getByLabel("Price", { exact: true }).fill("20000");
  await start.getByLabel("Agreed price (Amount finalised)").fill("20000");
  await start.getByRole("button", { name: "Start treatment" }).click();
  await expect(page.getByText("Treatment started ✓")).toBeVisible();

  await page.getByRole("button", { name: "Receive payment" }).click();
  const pay = page.getByRole("dialog");
  await pay.getByLabel("Paying by EMI (loan from a finance company)").check();
  const emi = pay.getByTestId("emi-box");
  await emi.getByLabel("Finance company", { exact: true }).fill("Bajaj Finserv");
  await emi.getByLabel("EMI approved amount", { exact: true }).fill("12000");
  await emi.getByLabel("Down payment", { exact: true }).fill("2000");
  await expect(pay.getByTestId("emi-sums")).toContainText("Finance company pays₹10,000.00");
  await expect(pay.getByTestId("emi-sums")).toContainText("Remaining (agreed − approved)₹8,000.00");

  // Down payment ₹2,000 = cash ₹1,000 + UPI ₹1,000 (the split row starts with what is left).
  const down = pay.getByTestId("emi-down-rows");
  await down.getByLabel("Amount", { exact: true }).fill("1000");
  await pay.getByRole("button", { name: /^Save receipt/ }).click();
  await expect(pay.getByText("The modes must add up to the down payment")).toBeVisible();
  await down.getByRole("button", { name: "Split into another mode" }).click();
  await expect(down.getByLabel("Amount", { exact: true }).nth(1)).toHaveValue(/1,?000/);
  await choose(page, down.getByRole("combobox", { name: "Mode" }).first(), "Cash");
  await choose(page, down.getByRole("combobox", { name: "Mode" }).nth(1), "UPI");

  // Remaining ₹8,000 now by UPI.
  const rest = pay.getByTestId("emi-rest-rows");
  await rest.getByLabel("Patient pays the remaining ₹8,000.00 now").check();
  await expect(rest.getByLabel("Amount", { exact: true })).toHaveValue(/8,?000/);
  await choose(page, rest.getByRole("combobox", { name: "Mode" }), "UPI");
  await expect(pay.getByTestId("emi-sums")).toContainText("Patient pays today₹10,000.00");
  await pay.getByRole("button", { name: "Save receipt — ₹10,000.00" }).click();
  await expect(page.getByText("Receipt of ₹10,000.00 saved").first()).toBeVisible();

  // The treatment card lists the three amounts with one receipt.
  await page.getByRole("button", { name: "Show payments" }).click();
  const card = page.getByTestId("treatment-payments");
  await expect(card.getByRole("row").filter({ hasText: "EMI down payment" })).toHaveCount(2);
  await expect(card.getByRole("row").filter({ hasText: "Remaining (agreed − approved)" })).toContainText("₹8,000.00");

  // Bills → Payments tab: "Advance for E2E Laser" links back to the treatment.
  await page.getByRole("tab", { name: "Bills", exact: true }).click();
  await page.getByRole("tab", { name: "Payments", exact: true }).click();
  const history = page.getByTestId("payment-history");
  await expect(history.getByRole("link", { name: "E2E Laser" }).first()).toBeVisible();
  await expect(history).not.toContainText("Kept as advance");

  // A refund from the treatment.
  await page.getByRole("button", { name: "Receive payment / refund" }).click();
  await choose(page, pay.getByLabel("Type"), "Refund from advance");
  await choose(page, pay.getByLabel("From"), "Treatment: E2E Laser");
  await choose(page, pay.getByRole("combobox", { name: "Mode" }), "Cash");
  await pay.getByLabel("Amount", { exact: true }).fill("500");
  await pay.getByRole("button", { name: "Save refund" }).click();
  await expect(page.getByText("Refund of ₹500.00 saved").first()).toBeVisible();
  await expect(history.getByRole("row").filter({ hasText: "Refund from" })).toContainText("E2E Laser");

  // The link opens the Care tab at the treatment.
  await history.getByRole("link", { name: "E2E Laser" }).first().click();
  await expect(page).toHaveURL(/tab=care#treatment-/);
  await page.getByRole("button", { name: "Show payments" }).click();
  await expect(page.getByTestId("treatment-payments").getByRole("row").filter({ hasText: "Refund" })).toContainText("−₹500.00");
});

// Owner 05/12/2026 (a patient's file): the same treatment started four times, and the
// finance company's mode picked in "Paid by" (counted twice). Both are now stopped.
test("starting an open treatment again needs a tick; the finance company's mode isn't offered in Paid by", async ({ page }) => {
  await newPatient(page, `E2E Dup ${Date.now()}`);
  await page.getByRole("tab", { name: "Care" }).click();
  const startOne = async () => {
    await page.getByRole("button", { name: "Start treatment" }).click();
    const d = page.getByRole("dialog");
    await d.getByLabel("Name on bills").fill("E2E Abdominoplasty");
    await d.getByLabel("Price", { exact: true }).fill("270000");
    return d;
  };
  let d = await startOne();
  await expect(d.getByTestId("treatment-duplicate")).toHaveCount(0);
  await d.getByRole("button", { name: "Start treatment" }).click();
  await expect(page.getByText("Treatment started ✓")).toBeVisible();

  d = await startOne();
  await expect(d.getByTestId("treatment-duplicate")).toContainText("already has “E2E Abdominoplasty”");
  await d.getByRole("button", { name: "Start treatment" }).click();
  await expect(d.getByText("Tick the box to start a second one")).toBeVisible();
  await d.getByLabel("Yes, start a second one").check();
  await d.getByRole("button", { name: "Start treatment" }).click();
  await expect(page.getByText("Treatment started ✓").first()).toBeVisible();

  // Paid by: the mode list has no "EMI – finance company".
  await page.getByRole("button", { name: "Receive payment" }).first().click();
  const pay = page.getByRole("dialog");
  await pay.getByRole("combobox", { name: "Mode" }).click();
  await expect(page.getByRole("option", { name: "Cash" })).toBeVisible();
  await expect(page.getByRole("option", { name: "EMI – finance company" })).toHaveCount(0);
});
