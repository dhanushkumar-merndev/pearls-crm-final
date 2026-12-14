import { describe, expect, it } from "vitest";
import type { z } from "zod";
import { clinicProfileSchema, createStaffSchema, numberSeriesSchema } from "./admin";
import { bookSchema, cancelSchema } from "./appointments";
import { istDateString } from "@pearl/shared";
import { billSchema, editPaymentSchema, finalizeSchema, paymentSchema } from "./billing";
import { admissionSchema, doctorHoursSchema, doctorLeaveSchema, editTreatmentSchema, followupSchema, startTreatmentSchema, stayChargesSchema } from "./clinical";
import { backupSchema, purgeSchema, targetSchema } from "./ops";
import { adjustStockSchema, purchaseSchema } from "./pharmacy";
import { quotationSchema, quoteSubtotal } from "./sales";
import { dripCampaignSchema, dripEnrollSchema, templateSchema, waTemplateSendSchema, waTextSchema } from "./whatsapp";

const TODAY = istDateString(new Date());

const errs = (schema: z.ZodType, value: unknown) => {
  const r = schema.safeParse(value);
  return r.success ? {} : Object.fromEntries(r.error.issues.map((i) => [i.path.join("."), i.message]));
};
const item = (id = "11111111-1111-4111-8111-111111111111") => ({ id, label: "x" });

describe("admin", () => {
  it("clinic profile: name and signatory required; GSTIN, state code, pincode and phones checked", () => {
    const good = {
      name: "Clinic", legal_name: "", gstin: "29abcde1234f1z5", llpin: "", address: "1 Road\n\nTown", city: "", state: "", state_code: "29",
      pincode: "560001", phones: "080 4123 4567", email: "", website: "", letterhead_qr_url: "", signatory_label: "Authorized Signatory",
      logo_path: null, terms: { procedure_receipt: "a\nb", pharmacy_invoice: "", final_bill: "", quotation: "Valid 30 days" },
    };
    expect(clinicProfileSchema.parse(good)).toMatchObject({ gstin: "29ABCDE1234F1Z5", address_lines: ["1 Road", "Town"], phones: ["080 4123 4567"] });
    expect(errs(clinicProfileSchema, { ...good, name: "", gstin: "bad", state_code: "2", pincode: "1", phones: "12", website: "x" })).toEqual({
      name: "required", gstin: "gstin", state_code: "clinic.badStateCode", pincode: "pincode", phones: "phone", website: "url",
    });
  });
  it("new staff: username shape, password rule, the admin-users request", () => {
    const r = createStaffSchema.parse({ full_name: "Ravi", role: "receptionist", username: " Ravi.K ", email: "", phone: "9845012345", password: "Pearl2026" });
    expect(r).toEqual({ action: "create", full_name: "Ravi", role: "receptionist", username: "ravi.k", phone_e164: "+919845012345", password: "Pearl2026" });
    expect(errs(createStaffSchema, { full_name: "", role: "", username: "R K", email: "x", phone: "1", password: "short" })).toEqual({
      full_name: "required", role: "choose", username: "username", email: "email", phone: "phone", password: "passwordShort",
    });
  });
  it("number series: needs {n}; next can't go below what was used", () => {
    expect(errs(numberSeriesSchema(965), { prefix: "PAC", format: "{prefix}/{fy}", next_value: "964", padding: "0" })).toEqual({
      format: "settings.series.formatNeedsN", next_value: "min",
    });
  });
});

describe("appointments", () => {
  it("booking needs a patient, doctor and a picked slot", () => {
    expect(errs(bookSchema, { who: null, doctor: null, date: "2026-10-24", slot: null, type: "consultation", notes: "", confirm: false })).toEqual({
      who: "choose", doctor: "choose", slot: "pickSlot",
    });
  });
  it("a cancel reason is a few words", () => {
    expect(errs(cancelSchema, { reason: "no" })).toEqual({ reason: "reasonShort" });
  });
});

describe("clinical", () => {
  it("doctor hours: end after start; leave: last day not before the first", () => {
    expect(errs(doctorHoursSchema, { weekday: "1", start: "13:00", end: "10:00", slot: "", capacity: "" })).toEqual({ end: "timeOrder" });
    expect(errs(doctorHoursSchema, { weekday: "1", start: "10:00", end: "13:00", slot: "3", capacity: "60" })).toEqual({ slot: "min", capacity: "max" });
    expect(errs(doctorLeaveSchema, { from: "2026-11-05", to: "2026-11-01", reason: "" })).toEqual({ to: "dateOrder" });
  });
  it("follow-up can't be due in the past", () => {
    expect(errs(followupSchema, { patient: item(), due: "2020-01-01", reason: "Call" })).toEqual({ due: "notPast" });
  });
  it("treatments: sessions, gaps and price; a price change needs a reason", () => {
    expect(errs(startTreatmentSchema, { template: null, name: "", doctor: null, start: "2026-10-24", sessions: "0", gaps: "0, x", pricing: "package", price: null, agreed: null, notes: "" })).toEqual({
      name: "required", sessions: "min", gaps: "intList", price: "required",
    });
    const edit = editTreatmentSchema({ package_price_paise: 100000, agreed_price_paise: null, status: "active" });
    expect(errs(edit, { name: "Botox", doctor: null, gaps: "0", price: 90000, agreed: null, status: "active", reason: "", notes: "" })).toEqual({
      reason: "treatments.reasonNeeded",
    });
  });
  it("admission: surgery not before admission; a doctor listed once", () => {
    const base = {
      patient: item(), admitted_at: "2026-10-24T10:00", treatment: "", room: null, room_label: "", procedures: "", diagnosis: "", anaesthesia: "",
      surgery_at: "2026-10-24T09:00", attender_name: "", attender_phone: "", attender_relation: "",
      surgeons: [{ doctor: item(), role: "primary" }, { doctor: item(), role: "assistant" }], reason: "",
    };
    expect(errs(admissionSchema(false), base)).toEqual({ surgery_at: "ip.surgeryBeforeAdmission", "surgeons.1.doctor": "duplicateValue" });
    expect(errs(admissionSchema(true), { ...base, surgery_at: "", surgeons: [] })).toEqual({ reason: "required" });
  });
});

describe("billing", () => {
  const line = { kind: "service", description: "Consultation", hsn_sac: "", rate_paise: 50000, qty: "1", discount_type: "amount", discount_amount: 0, discount_percent: "", gst_rate_bp: 0 };
  it("each line: description, rate, quantity; discount within the line amount", () => {
    const schema = billSchema({ taxInclusive: true, amend: false });
    expect(errs(schema, { doctor: null, referred_by: "", bill_date: TODAY, lines: [line], reason: "" })).toEqual({});
    expect(errs(schema, { doctor: null, referred_by: "", bill_date: TODAY, lines: [{ ...line, description: "", rate_paise: null, qty: "0" }], reason: "" })).toEqual({
      "lines.0.description": "required", "lines.0.rate_paise": "required", "lines.0.qty": "min",
    });
    expect(errs(schema, { doctor: null, referred_by: "", bill_date: TODAY, lines: [{ ...line, discount_amount: 60000 }], reason: "" })).toEqual({
      "lines.0.discount_amount": "bill.discountTooBig",
    });
    expect(errs(schema, { doctor: null, referred_by: "", bill_date: TODAY, lines: [{ ...line, kind: "pharmacy", medicine: item(), batch_id: null }], reason: "" })).toEqual({
      "lines.0.batch_id": "errors.batch_required",
    });
    expect(errs(schema, { doctor: null, referred_by: "", bill_date: TODAY, lines: [], reason: "" })).toEqual({ lines: "noRows" });
  });
  it("reception's discount limit: 20% of ₹500 is ₹100; more is refused before saving (an admin has none)", () => {
    const reception = billSchema({ taxInclusive: true, amend: false, maxDiscountBp: 2000 });
    const bill = (l: object) => ({ doctor: null, referred_by: "", bill_date: TODAY, lines: [{ ...line, ...l }], reason: "" });
    expect(errs(reception, bill({ discount_amount: 10000 }))).toEqual({});
    expect(errs(reception, bill({ discount_amount: 10001 }))).toEqual({ "lines.0.discount_amount": "bill.discountOverLimit" });
    expect(errs(reception, bill({ discount_type: "percent", discount_amount: null, discount_percent: "25" }))).toEqual({
      "lines.0.discount_percent": "bill.discountOverLimit",
    });
    expect(errs(billSchema({ taxInclusive: true, amend: false, maxDiscountBp: null }), bill({ discount_amount: 40000 }))).toEqual({});
  });
  it("the bill's date: needed, within a year of today (owner 27/11/2026)", () => {
    const schema = billSchema({ taxInclusive: true, amend: false });
    expect(errs(schema, { doctor: null, referred_by: "", bill_date: "", lines: [line], reason: "" })).toEqual({ bill_date: "required" });
    expect(errs(schema, { doctor: null, referred_by: "", bill_date: "2001-01-01", lines: [line], reason: "" })).toEqual({ bill_date: "withinYear" });
  });
  it("an amendment needs a reason", () => {
    expect(errs(billSchema({ taxInclusive: true, amend: true }), { doctor: null, referred_by: "", bill_date: TODAY, lines: [line], reason: "" })).toEqual({ reason: "required" });
  });
  it("finalize: no more than due, each amount has a mode, advance within credit", () => {
    const schema = finalizeSchema({ due: 100000, credit: 20000, needsReason: false });
    expect(errs(schema, { use_advance: 30000, rows: [{ key: "a", mode: null, amount: 80000, reference: "" }], reason: "" })).toEqual({
      use_advance: "bill.advanceTooMuch", "rows.0.mode": "choose", "rows.0.amount": "bill.overpaid",
    });
  });
  it("finalize with EMI (owner 14/12/2026): plan checks, down paid in full, EMI money adds to the advance", () => {
    const schema = finalizeSchema({ due: 10000000, credit: 0, needsReason: false, agreed: 10000000 });
    const row = (amount: number | null, mode = true) => ({ key: "d", mode: mode ? item() : null, amount, reference: "" });
    const base = { use_advance: null, rows: [], reason: "", emi: true, provider: "Bajaj", approved: 6000000, down: 1000000, finance_paid: false };
    expect(errs(schema, { ...base, provider: "", approved: 15000000, down_rows: [row(500000, false)] })).toEqual({
      provider: "required", approved: "payment.emiOverAgreed", "down_rows.0.mode": "choose", "down_rows.0.amount": "payment.downMustMatch",
    });
    expect(errs(schema, { ...base, down_rows: [row(500000)] })).toEqual({ "down_rows.0.amount": "payment.downMustMatch" });
    // Down 10,000 now: up to 10,000 of advance; with the finance company paid too, up to 60,000.
    expect(errs(schema, { ...base, down_rows: [row(1000000)], use_advance: 2000000 })).toEqual({ use_advance: "bill.advanceTooMuch" });
    expect(errs(schema, { ...base, finance_paid: true, down_rows: [row(1000000)], use_advance: 6000000, rows: [{ key: "c", mode: item(), amount: 4000000, reference: "" }] })).toEqual({});
    expect(errs(schema, { ...base, down: null, down_rows: [] })).toEqual({ down: "bill.emiNothingNow" });
    // Without EMI the EMI fields are ignored.
    expect(errs(schema, { use_advance: null, rows: [], reason: "", emi: false, provider: "", approved: null, down: null, finance_paid: false, down_rows: [] })).toEqual({});
  });
  it("payment: more than ₹0, not more than the bill owes", () => {
    expect(errs(paymentSchema(5000), { kind: "payment", mode: item(), amount: 6000, reference: "", note: "" })).toEqual({ amount: "payment.tooMuch" });
    expect(errs(paymentSchema(null), { kind: "advance", mode: null, amount: 0, reference: "", note: "" })).toEqual({ mode: "choose", amount: "amountPositive" });
  });
});

describe("pharmacy", () => {
  const pl = {
    key: "a", item: item(), batch_no: "B1", expiry: "2099-03", qty: "10", free_qty: "", purchase_price_paise: 1000, mrp_paise: 2000,
    selling_price_paise: 1800, gst_rate_bp: 500,
  };
  it("purchase: expired strip, selling above MRP, the same batch twice", () => {
    expect(errs(purchaseSchema, { supplier: item(), invoice_no: "INV1", invoice_date: "2026-10-01", notes: "", lines: [pl] })).toEqual({});
    expect(errs(purchaseSchema, {
      supplier: null, invoice_no: "", invoice_date: "2999-01-01", notes: "",
      lines: [{ ...pl, expiry: "2020-01", selling_price_paise: 2500 }, { ...pl, key: "b" }],
    })).toEqual({
      supplier: "choose", invoice_no: "required", invoice_date: "notFuture", "lines.0.expiry": "errors.expired_batch",
      "lines.0.selling_price_paise": "pharmacy.sellingAboveMrp",
    });
    // Cross-line checks run once each field is right.
    expect(errs(purchaseSchema, { supplier: item(), invoice_no: "INV1", invoice_date: "2026-10-01", notes: "", lines: [pl, { ...pl, key: "b" }] })).toEqual({
      "lines.1.batch_no": "duplicateValue",
    });
  });
  it("stock adjustment can't remove more than is on hand; a count may be 0", () => {
    expect(errs(adjustStockSchema(5), { kind: "damaged", qty: "6", reason: "Broken strip" })).toEqual({ qty: "errors.stock_insufficient" });
    expect(errs(adjustStockSchema(5), { kind: "count_correction", qty: "0", reason: "Counted" })).toEqual({});
    expect(errs(adjustStockSchema(5), { kind: "patient_return", qty: "0", reason: "Back" })).toEqual({ qty: "errors.invalid_quantity" });
  });
});

describe("whatsapp", () => {
  const ID = "11111111-1111-4111-8111-111111111111";
  it("template: purpose optional, one value per {{n}}", () => {
    expect(templateSchema(2).parse({ purpose: "", variable_map: ["name", "appt_date"], active: true })).toEqual({
      purpose: null, variable_map: ["name", "appt_date"], active: true,
    });
    expect(errs(templateSchema(2), { purpose: "x", variable_map: ["name", ""], active: true })).toEqual({ purpose: "choose", "variable_map.1": "choose" });
    expect(errs(templateSchema(1), { purpose: "followup", variable_map: [], active: true })).toEqual({ variable_map: "choose" });
  });
  it("drip campaign: steps in time order become minutes; trigger must suit the audience", () => {
    const good = {
      name: " Aftercare ", description: "", trigger: "treatment_completed", audience: "patient", stop_on_reply: true, stop_on_booking: true, active: true,
      steps: [{ template_id: ID, days: "0", hours: "2" }, { template_id: ID, days: "7", hours: "0" }],
    };
    expect(dripCampaignSchema.parse(good)).toMatchObject({ name: "Aftercare", description: null, steps: [{ offset_minutes: 120 }, { offset_minutes: 10080 }] });
    expect(errs(dripCampaignSchema, { ...good, audience: "lead" })).toEqual({ trigger: "drips.triggerAudience" });
    expect(errs(dripCampaignSchema, { ...good, trigger: "lead_created" })).toEqual({ trigger: "drips.triggerAudience" });
    expect(dripCampaignSchema.safeParse({ ...good, audience: "lead", trigger: "manual" }).success).toBe(true);
    expect(errs(dripCampaignSchema, { ...good, steps: [good.steps[1], good.steps[0]] })).toEqual({ "steps.1.days": "drips.stepOrder" });
    expect(errs(dripCampaignSchema, { ...good, name: "", steps: [] })).toEqual({ name: "required", steps: "drips.noSteps" });
    expect(errs(dripCampaignSchema, { ...good, steps: [{ template_id: "", days: "", hours: "24" }] })).toEqual({
      "steps.0.template_id": "choose", "steps.0.days": "required", "steps.0.hours": "max",
    });
  });
  it("sending: a template must be picked; text required and at most 4096 characters", () => {
    expect(errs(waTemplateSendSchema, { template_id: "" })).toEqual({ template_id: "choose" });
    expect(errs(waTextSchema, { text: "  " })).toEqual({ text: "required" });
    expect(errs(waTextSchema, { text: "x".repeat(4097) })).toEqual({ text: "tooLong" });
    expect(waTextSchema.parse({ text: " Hi " })).toEqual({ text: "Hi" });
    expect(errs(dripEnrollSchema, { campaign_id: "nope" })).toEqual({ campaign_id: "choose" });
  });
});

describe("backup centre and targets", () => {
  it("backup: at least one kind; the date is optional and not in the future", () => {
    expect(errs(backupSchema, { purposes: [], before: "" })).toEqual({ purposes: "choose" });
    expect(errs(backupSchema, { purposes: ["prescription"], before: "2199-01-01" })).toEqual({ before: "notFuture" });
    expect(backupSchema.parse({ purposes: ["prescription"], before: "" })).toEqual({ purposes: ["prescription"], before: null });
  });
  it("purge: recordings and photos only, with a date", () => {
    expect(errs(purgeSchema, { purposes: ["prescription"], before: "2026-01-01" })).toEqual({ "purposes.0": "choose" });
    expect(errs(purgeSchema, { purposes: ["call_recording"], before: "" })).toEqual({ before: "required" });
    expect(purgeSchema.safeParse({ purposes: ["call_recording", "selfie"], before: "2026-01-01" }).success).toBe(true);
  });
  it("targets are whole numbers or empty", () => {
    expect(errs(targetSchema, { value: "12.5" })).toEqual({ value: "wholeNumber" });
    expect(targetSchema.safeParse({ value: "" }).success).toBe(true);
    expect(targetSchema.safeParse({ value: " 40 " }).success).toBe(true);
  });
});

describe("stayChargesSchema (Add charges on an IP stay)", () => {
  const schema = stayChargesSchema;
  const line = { service: null, description: "Nursing care", category: null, qty: "2", rate_paise: 150000 };
  it("accepts several lines on a day of the stay", () => {
    expect(schema.parse({ date: "2026-11-01", lines: [line, { ...line, description: "Dressing", qty: "1", rate_paise: 50000 }] })).toEqual({
      date: "2026-11-01",
      lines: [
        { service: null, description: "Nursing care", category: null, qty: 2, rate_paise: 150000 },
        { service: null, description: "Dressing", category: null, qty: 1, rate_paise: 50000 },
      ],
    });
  });
  it("needs at least one line", () => {
    expect(errs(schema, { date: "2026-11-01", lines: [] })).toEqual({ lines: "noRows" });
  });
  it("points at the line that is missing its name or rate", () => {
    expect(errs(schema, { date: "2026-11-01", lines: [line, { ...line, description: " ", rate_paise: null }] })).toEqual({
      "lines.1.description": "required",
      "lines.1.rate_paise": "required",
    });
  });
  it("takes any day, before the admission or after today, but needs one", () => {
    expect(schema.safeParse({ date: "2026-10-29", lines: [line] }).success).toBe(true);
    expect(schema.safeParse({ date: "2026-11-30", lines: [line] }).success).toBe(true);
    expect(errs(schema, { date: "", lines: [line] })).toEqual({ date: "required" });
  });
  it("refuses a zero quantity", () => {
    expect(errs(schema, { date: "2026-11-01", lines: [{ ...line, qty: "0" }] })).toEqual({ "lines.0.qty": "min" });
  });
});

describe("sales", () => {
  const today = () => "2026-11-20";
  const line = { treatment: null, name: "PRP", qty: "2", price: 150_000 };
  it("quotation: at least one line; each line named, 1–100, priced; the discount no more than the lines; not valid in the past", () => {
    const schema = quotationSchema(today);
    expect(schema.parse({ items: [line], discount: 50_000, validUntil: "2026-12-05", note: " EMI " })).toMatchObject({
      items: [{ name: "PRP", qty: 2, price: 150_000 }], discount: 50_000, validUntil: "2026-12-05", note: "EMI",
    });
    expect(errs(schema, { items: [], discount: null, validUntil: "", note: "" })).toEqual({ items: "noRows" });
    expect(errs(schema, { items: [{ treatment: null, name: " ", qty: "0", price: null }], discount: null, validUntil: "2026-11-19", note: "" })).toMatchObject({
      "items.0.name": "required", "items.0.qty": expect.any(String), "items.0.price": "required", validUntil: "notPast",
    });
    expect(errs(schema, { items: [line], discount: 300_001, validUntil: "", note: "" })).toEqual({ discount: "leads.quote.discountTooBig" });
    expect(errs(schema, { items: [line], discount: 300_000, validUntil: "2026-11-20", note: "" })).toEqual({});
    expect(errs(schema, { items: Array(21).fill(line), discount: null, validUntil: "", note: "" })).toEqual({ items: "tooMany" });
    expect(quoteSubtotal([{ qty: "2", price: 150_000 }, { qty: 1, price: null }, { qty: "x", price: 5 }])).toBe(300_000);
  });

});

describe("editPaymentSchema (owner 09/12/2026: ₹200 cash → ₹500 UPI)", () => {
  it("needs a mode, an amount and a reason", () => {
    expect(errs(editPaymentSchema(null), { mode: null, amount: null, reference: "", reason: "" })).toEqual({
      mode: "choose",
      amount: "required",
      reason: "required",
    });
  });
  it("keeps a bill payment within what the bill allows", () => {
    expect(errs(editPaymentSchema(80000), { mode: item(), amount: 90000, reference: "", reason: "wrong amount" })).toEqual({ amount: "editPayment.tooMuch" });
    expect(editPaymentSchema(80000).parse({ mode: item(), amount: 50000, reference: " UPI-1 ", reason: "wrong mode" })).toEqual({
      mode: item().id,
      amount: 50000,
      reference: "UPI-1",
      reason: "wrong mode",
    });
  });
  it("an advance has no limit here (the database checks refunds)", () => {
    expect(errs(editPaymentSchema(null), { mode: item(), amount: 9_000_000, reference: "", reason: "was more" })).toEqual({});
  });
});
