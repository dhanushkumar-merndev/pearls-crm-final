import { expect, test } from "@playwright/test";
import { choose, newBill, open, pickMonth, STATE, uniquePhone } from "./helpers";

// Phase 21d (owner 04/12/2026): HSN on the purchase, a posted purchase edited with a reason, and the
// pharmacy tax invoice printing HSN, taxable value, CGST and SGST. Needs a backend (E2E_DB=1).
test.skip(!process.env.E2E_DB, "needs the Supabase backend (E2E_DB=1)");
test.use({ storageState: STATE.reception });
test.setTimeout(90_000);

test("purchase with HSN, edit after posting, sell, print a CGST + SGST tax invoice", async ({ page }) => {
  const stamp = Date.now();
  const medicine = `E2E Saline ${stamp}`;

  await open(page, "/pharmacy/purchases/new");
  await page.getByRole("combobox", { name: "Supplier" }).click();
  await page.getByPlaceholder("Type to search…").fill(`E2E Supplier ${stamp}`);
  await page.getByRole("option", { name: `Add “E2E Supplier ${stamp}”` }).click();
  await page.getByLabel("Supplier invoice no.").fill(`E2E-T${stamp}`);
  await page.getByRole("combobox", { name: "Medicine" }).click();
  await page.getByPlaceholder("Type to search…").fill(medicine);
  await page.getByRole("option", { name: `Add “${medicine}”` }).click();
  await page.getByLabel("Batch", { exact: true }).fill("TX1");
  await pickMonth(page, page.getByLabel("Expiry", { exact: true }), "2030-12");
  await page.getByLabel("Qty", { exact: true }).fill("10");
  await page.getByLabel("Purchase price", { exact: true }).fill("40");
  await page.getByLabel("MRP", { exact: true }).fill("100");
  await choose(page, page.getByLabel("GST", { exact: true }), "12%");
  await page.getByLabel("HSN code", { exact: true }).fill("123");
  await page.getByRole("button", { name: "Post to stock" }).click();
  await expect(page.getByLabel("HSN code", { exact: true })).toHaveAttribute("aria-invalid", "true");
  await page.getByLabel("HSN code", { exact: true }).fill("30049099");
  await page.getByRole("button", { name: "Post to stock" }).click();
  await page.getByRole("dialog").getByRole("button", { name: "Post to stock" }).click();
  await expect(page.getByText(`Purchase E2E-T${stamp} posted to stock ✓`)).toBeVisible();
  await expect(page.getByRole("cell", { name: "30049099" })).toBeVisible();

  // Typed 10, the invoice said 12: edit the posted purchase (a reason is needed).
  await page.getByRole("button", { name: "Edit purchase" }).click();
  await page.getByLabel("Qty", { exact: true }).fill("12");
  await page.getByRole("button", { name: "Save changes" }).click();
  await expect(page.getByLabel("Reason for the change")).toHaveAttribute("aria-invalid", "true");
  await page.getByLabel("Reason for the change").fill("invoice said 12");
  await page.getByRole("button", { name: "Save changes" }).click();
  await expect(page.getByText(`Purchase E2E-T${stamp} changed — stock updated`)).toBeVisible();
  await expect(page.getByText("edited once")).toBeVisible();

  // Sell 2 and print the tax invoice.
  await open(page, "/patients/new");
  const name = `E2E Tax ${stamp}`;
  await page.getByLabel("Full name").fill(name);
  await page.getByLabel("Mobile number").fill(uniquePhone());
  await page.getByRole("button", { name: "Save patient" }).first().click();
  await expect(page.getByRole("heading", { level: 1 })).toHaveText(name);
  await page.getByRole("tab", { name: "Bills", exact: true }).click();
  await newBill(page, "New pharmacy bill");
  await expect(page.getByRole("heading", { level: 1 })).toContainText("Pharmacy invoice", { timeout: 30_000 });
  await page.getByRole("combobox", { name: "Medicine" }).click();
  await page.getByPlaceholder("Type to search…").fill(medicine);
  await page.getByRole("option", { name: new RegExp(medicine) }).first().click();
  await expect(page.getByLabel("Batch", { exact: true })).toHaveText(/TX1 · exp 12\/2030 · 12 left/);
  await page.getByLabel("Qty", { exact: true }).fill("2");
  await page.getByRole("button", { name: "Finalize bill" }).click();
  const dialog = page.getByRole("dialog");
  await dialog.getByRole("combobox", { name: "Mode" }).click();
  await page.getByRole("option", { name: "Cash", exact: true }).click();
  await dialog.getByRole("button", { name: "Fully paid" }).click();
  await expect(page.getByText(/^Bill .+ finalized$/)).toBeVisible();

  const href = await page.getByRole("link", { name: "Print" }).first().getAttribute("href");
  await page.goto(href!);
  await expect(page.getByText("Tax invoice")).toBeVisible();
  const lines = page.getByTestId("bill-lines");
  await expect(lines.locator("thead th")).toContainText(["HSN", "Taxable", "CGST %", "CGST", "SGST %", "SGST"]);
  await expect(lines.getByRole("cell", { name: "30049099" })).toBeVisible();
  await expect(lines.getByRole("cell", { name: "6%" }).first()).toBeVisible();
  await expect(page.getByTestId("hsn-summary")).toContainText("30049099");
  await expect(page.locator(".totals")).toContainText("CGST");
  await expect(page.locator(".totals")).toContainText("SGST");
});
