import { expect, test, type Page } from "@playwright/test";
import { choose, open, STATE, uniquePhone, newBill } from "./helpers";

// Owner 09/12/2026: "a bill paid ₹200 cash, I want to change it to ₹500 UPI — same bill". And the Care
// tab gets the money boxes the Bills tab has.
test.skip(!process.env.E2E_DB, "needs the Supabase backend (E2E_DB=1)");
test.use({ storageState: STATE.reception });

async function newPatient(page: Page, name: string) {
  await open(page, "/patients/new");
  await page.getByLabel("Full name").fill(name);
  await page.getByLabel("Mobile number").fill(uniquePhone());
  await page.getByRole("button", { name: "Save patient" }).first().click();
  await expect(page.getByRole("heading", { level: 1 })).toHaveText(name, { timeout: 30_000 });
}

test("a ₹200 cash payment becomes ₹500 UPI on the same bill; the bill's balance follows", async ({ page }) => {
  test.setTimeout(90_000);
  await newPatient(page, `E2E EditPay ${Date.now()}`);
  await page.getByRole("tab", { name: "Bills", exact: true }).click();
  await newBill(page, "New surgery bill");
  await expect(page).toHaveURL(/\/bills\/[0-9a-f-]{36}$/);
  await page.getByRole("combobox", { name: "Service or item" }).first().click();
  await page.getByPlaceholder("Type to search…").fill("Consultation");
  await page.getByRole("option", { name: /^Consultation/ }).first().click();
  await page.getByLabel("Rate", { exact: true }).first().fill("800");
  await page.getByRole("button", { name: "Finalize bill" }).click();
  const dialog = page.getByRole("dialog");
  await dialog.getByLabel("Amount", { exact: true }).first().fill("");
  await dialog.getByRole("button", { name: /^Nothing paid now/ }).click();
  await expect(page.getByText(/^Bill .+ finalized$/)).toBeVisible();
  const total = (await page.getByTestId("bill-balance").innerText()).trim();

  await page.getByRole("button", { name: "Add payment" }).click();
  await choose(page, dialog.getByRole("combobox", { name: "Mode" }), "Cash");
  await dialog.getByLabel("Amount", { exact: true }).fill("200");
  await dialog.getByRole("button", { name: /^Save receipt/ }).click();
  await expect(page.getByText("Receipt of ₹200.00 saved").first()).toBeVisible();
  const payments = page.getByTestId("bill-payments");
  await expect(payments).toContainText("Cash");
  await expect(payments).toContainText("₹200.00");

  // Edit: a reason is needed; the mode and amount change; same bill.
  await payments.getByRole("button", { name: /^Edit payment ₹200\.00/ }).click();
  const edit = page.getByRole("dialog");
  await expect(edit.getByText(/^At most ₹/)).toBeVisible();
  await choose(page, edit.getByRole("combobox", { name: "Mode" }), "UPI");
  await edit.getByLabel("Amount", { exact: true }).fill("500");
  await edit.getByLabel("Reference", { exact: true }).fill("UPI-E2E-EDIT");
  await edit.getByRole("button", { name: "Save changes" }).click();
  await expect(edit.getByLabel("Why are you changing it?")).toHaveAttribute("aria-invalid", "true");
  await edit.getByLabel("Why are you changing it?").fill("E2E typed the wrong mode");
  await edit.getByRole("button", { name: "Save changes" }).click();
  await expect(page.getByText("Payment changed to ₹500.00").first()).toBeVisible();
  await expect(payments).toContainText("UPI");
  await expect(payments).toContainText("UPI-E2E-EDIT");
  await expect(payments).toContainText("₹500.00");
  await expect(payments).toContainText("edited");
  await expect(payments).not.toContainText("Cash");
  await expect(page.getByTestId("bill-balance")).not.toHaveText(total);

  // The history shows what it was.
  await payments.getByRole("button", { name: /^Edit payment ₹500\.00/ }).click();
  await expect(edit.getByTestId("payment-history-changes")).toContainText("₹200.00 · Cash → ₹500.00 · UPI");
  await expect(edit.getByTestId("payment-history-changes")).toContainText("E2E typed the wrong mode");
  // More than the bill is refused before saving.
  await edit.getByLabel("Amount", { exact: true }).fill("99999");
  await edit.getByLabel("Why are you changing it?").fill("too much");
  await edit.getByRole("button", { name: "Save changes" }).click();
  await expect(edit.getByText("More than the bill allows")).toBeVisible();
  await page.keyboard.press("Escape");

  // The patient's Payments list offers the same edit.
  await page.getByRole("link", { name: /^Back/ }).first().click();
  await page.getByRole("tab", { name: "Bills", exact: true }).click();
  await page.getByRole("tab", { name: "Payments", exact: true }).click();
  await expect(page.getByTestId("payment-history").getByRole("button", { name: /^Edit payment ₹500\.00/ })).toBeVisible();
});

test("Care shows the money boxes of all treatments", async ({ page }) => {
  await newPatient(page, `E2E CareKpi ${Date.now()}`);
  await page.getByRole("tab", { name: "Care" }).click();
  await expect(page.getByTestId("care-totals")).toHaveCount(0); // no treatment yet
  await page.getByRole("button", { name: "Start treatment" }).click();
  const start = page.getByRole("dialog");
  await start.getByLabel("Name on bills").fill("E2E Peel");
  await start.getByLabel("Price", { exact: true }).fill("12000");
  await start.getByLabel("Agreed price (Amount finalised)").fill("10000");
  await start.getByRole("button", { name: "Start treatment" }).click();
  await expect(page.getByText("Treatment started ✓")).toBeVisible();
  const totals = page.getByTestId("care-totals");
  await expect(totals).toContainText("Treatment amount₹10,000.00");
  await expect(totals).toContainText("Paid₹0.00");
  await expect(totals).toContainText("Balance due₹10,000.00");
  await expect(totals).toContainText("Open treatments1");

  await page.getByRole("button", { name: "Receive payment" }).click();
  const pay = page.getByRole("dialog");
  await choose(page, pay.getByRole("combobox", { name: "Mode" }).first(), "Cash");
  await pay.getByLabel("Amount", { exact: true }).first().fill("4000");
  await pay.getByRole("button", { name: /^Save receipt/ }).click();
  await expect(page.getByText("Receipt of ₹4,000.00 saved").first()).toBeVisible();
  await expect(totals).toContainText("Paid₹4,000.00");
  await expect(totals).toContainText("Balance due₹6,000.00");
});
