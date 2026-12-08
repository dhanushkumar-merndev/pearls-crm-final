"use client";

import { useIsFetching, useIsMutating, useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { BadgePercent, CheckCheck, CirclePlus, Eye, Save, Trash2, X } from "lucide-react";
import { useRouter } from "next/navigation";
import { useTranslations } from "next-intl";
import { useMemo, useState } from "react";
import { computeBillTotals, computeLine, formatINR, istDateString, LineError, readSettings, type DiscountType, type LineResult } from "@pearl/shared";
import { MoneyInput, GST_RATES_BP } from "@/components/forms/money-input";
import { LibraryCombobox, type LibraryItem } from "@/components/library-combobox";
import { Button } from "@/components/ui/button";
import { Card } from "@/components/ui/card";
import { DatePicker } from "@/components/ui/date-picker";
import { Checkbox, Field, Select } from "@/components/ui/form";
import { Input } from "@/components/ui/input";
import { StickyActions } from "@/components/ui/page";
import { asAppError, newId, rpc } from "@/lib/rpc";
import { getSupabaseBrowser } from "@/lib/supabase/client";
import { useMe } from "@/lib/use-me";
import { cn } from "@/lib/utils";
import { billSchema } from "@/lib/schemas/billing";
import { useFeedback } from "@/lib/use-feedback";
import { useZodForm } from "@/lib/use-zod-form";
import { FinalBillTools, type SuggestedLine } from "./final-bill-tools";
import { MedicinePicker } from "./medicine-picker";
import type { Bill, BillItem } from "./types";

export interface EditLine {
  key: string;
  kind: string;
  service: LibraryItem | null;
  /** Pharmacy lines: the medicine and the batch it is sold from. */
  medicine: LibraryItem | null;
  batch_id: string | null;
  category: LibraryItem | null;
  description: string;
  hsn_sac: string;
  rate_paise: number | null;
  qty: string;
  discount_type: DiscountType;
  /** paise for ₹, percent text for % (e.g. "10" or "12.5") */
  discount_amount: number | null;
  discount_percent: string;
  gst_rate_bp: number;
  // kept from the stored line (pharmacy batches, rooms, doctors, carried-in lines…)
  rest: Partial<BillItem>;
}

const item = (id: string | null, label: string | null): LibraryItem | null =>
  id ? { id, label: label ?? "", subtitle: null, on_the_fly: false, defaults: {} } : null;

export function lineFrom(i: BillItem): EditLine {
  return {
    key: i.id,
    kind: i.kind,
    service: item(i.service_id, i.description),
    medicine: i.kind === "pharmacy" ? item(i.pharmacy_item_id, i.description) : null,
    batch_id: i.batch_id,
    category: item(i.category_id, i.category),
    description: i.description,
    hsn_sac: i.hsn_sac ?? "",
    rate_paise: i.rate_paise,
    qty: String(Number(i.qty)),
    discount_type: i.discount_type,
    discount_amount: i.discount_type === "amount" ? i.discount_value : null,
    discount_percent: i.discount_type === "percent" ? String(i.discount_value / 100) : "",
    gst_rate_bp: i.gst_rate_bp,
    rest: i,
  };
}

export function emptyLine(kind = "service"): EditLine {
  return {
    key: newId(), kind, service: null, medicine: null, batch_id: null, category: null, description: "", hsn_sac: "", rate_paise: null, qty: "1",
    discount_type: "amount", discount_amount: 0, discount_percent: "", gst_rate_bp: 0, rest: {},
  };
}

function discountValue(l: EditLine): number {
  return l.discount_type === "percent" ? Math.round(Number(l.discount_percent || 0) * 100) : (l.discount_amount ?? 0);
}

/** Live preview with the same maths the database uses (packages/shared/src/gst.ts). */
export function previewLine(l: EditLine, taxInclusive: boolean): { result: LineResult | null; error: string | null } {
  const qty = Number(l.qty);
  if (l.rate_paise === null || !Number.isFinite(qty) || qty <= 0) return { result: null, error: l.qty && qty <= 0 ? "invalid_quantity" : null };
  try {
    return {
      result: computeLine({
        ratePaise: l.rate_paise,
        qtyMilli: Math.round(qty * 1000),
        discountType: l.discount_type,
        discountValue: discountValue(l),
        gstRateBp: l.gst_rate_bp,
        taxInclusive,
      }),
      error: null,
    };
  } catch (e) {
    return { result: null, error: e instanceof LineError ? e.message : "invalid_input" };
  }
}

export function toPayloadLine(l: EditLine) {
  return {
    ...l.rest,
    kind: l.kind,
    service_id: l.kind === "pharmacy" ? null : (l.service?.id ?? null),
    pharmacy_item_id: l.kind === "pharmacy" ? (l.medicine?.id ?? null) : (l.rest.pharmacy_item_id ?? null),
    batch_id: l.kind === "pharmacy" ? l.batch_id : (l.rest.batch_id ?? null),
    category_id: l.category?.id ?? null,
    description: l.description.trim(),
    hsn_sac: l.hsn_sac.trim() || null,
    rate_paise: l.rate_paise ?? 0,
    qty: Number(l.qty),
    discount_type: l.discount_type,
    discount_value: discountValue(l),
    gst_rate_bp: l.gst_rate_bp,
  };
}

/**
 * Draft bill editor (and "Edit" of a finalized bill by reception or admin, with a reason). Every amount shown is a live preview; the
 * database recalculates everything on save, with the same rules.
 */
export function BillEditor({
  bill,
  amend = false,
  onAmended,
  onFinalize,
  onPreview,
}: {
  bill: Bill;
  amend?: boolean;
  onAmended?: () => void;
  /** Opens the finalize dialog. It lives in the parent: saving bumps the version, which remounts this editor. */
  onFinalize?: (saved: Bill) => void;
  /** Saves, then shows the bill as it will print (the pop-up lives in the parent for the same reason). */
  onPreview?: (saved: Bill) => void;
}) {
  const t = useTranslations("bill");
  const router = useRouter();
  const me = useMe();
  const queryClient = useQueryClient();
  const { saved, failed } = useFeedback();
  const ownLines = bill.items.filter((i) => i.kind !== "carried_in");
  const carried = bill.items.filter((i) => i.kind === "carried_in");
  // A pharmacy invoice sells medicines from batches; other bills list services.
  const lineKind = bill.bill_type === "pharmacy_invoice" ? "pharmacy" : "service";
  const [lines, setLines] = useState<EditLine[]>(() => (ownLines.length ? ownLines.map(lineFrom) : [emptyLine(lineKind)]));
  const [doctor, setDoctor] = useState<LibraryItem | null>(item(bill.doctor_id, bill.doctor));
  const [referredBy, setReferredBy] = useState(bill.referred_by_text ?? "");
  const [taxInclusive, setTaxInclusive] = useState(bill.tax_inclusive);
  // The bill's date: the day it was made, kept until someone changes it (owner 27/11/2026).
  const [billDate, setBillDate] = useState(() => istDateString(new Date(bill.bill_at ?? bill.created_at)));
  const [reason, setReason] = useState("");
  // A patch can be a function of the line as it is now: pickers answer after a round trip,
  // and must not overwrite what was typed meanwhile.
  // Discount rules (Admin → Settings → Billing): reception's limit, and what to offer only when the patient
  // bargains. An admin has no limit; the database checks the limit again on save.
  const rules = useQuery({
    queryKey: ["app_settings", "billing"],
    queryFn: async () => {
      const { data } = await getSupabaseBrowser().from("app_settings").select("value").eq("section", "billing").maybeSingle();
      return readSettings("billing", data?.value);
    },
    staleTime: 5 * 60_000,
  });
  const isAdmin = me?.role === "admin";
  const maxBp = isAdmin || !rules.data ? null : rules.data.receptionist_max_discount_bp;
  const bargainBp = rules.data ? Math.min(rules.data.bargain_discount_bp, maxBp ?? rules.data.bargain_discount_bp) : null;
  const pct = (bp: number) => `${bp / 100}%`;
  const schema = useMemo(() => billSchema({ taxInclusive, amend, maxDiscountBp: maxBp }), [taxInclusive, amend, maxBp]);
  const checks = useZodForm(schema);
  const update = (key: string, patch: Partial<EditLine> | ((current: EditLine) => Partial<EditLine>)) => {
    setLines((ls) => ls.map((l) => (l.key === key ? { ...l, ...(typeof patch === "function" ? patch(l) : patch) } : l)));
    // Any edit on a line clears that line's messages (they are re-checked on save).
    const i = lines.findIndex((l) => l.key === key);
    for (const f of ["description", "rate_paise", "qty", "discount_amount", "discount_percent", "hsn_sac", "medicine", "batch_id"]) checks.clear(`lines.${i}.${f}`);
  };
  const lineError = (i: number, field: string) => checks.error(`lines.${i}.${field}`);

  const previews = useMemo(() => lines.map((l) => previewLine(l, taxInclusive)), [lines, taxInclusive]);
  const totals = useMemo(() => computeBillTotals(previews.map((p) => p.result).filter((r): r is LineResult => r !== null)), [previews]);

  // A picker or the final-bill tools still waiting for the server (a medicine's batches, a service
  // added on the fly, the bill reloading after "Include bills"): the line isn't complete yet, so Save
  // and Finalize wait too. Clicked meanwhile, the check failed and the late answer cleared its
  // message, so the click seemed to do nothing on a slow server (31/10/2026).
  const fetching = useIsFetching({ predicate: (q) => q.queryKey[0] === "batches" || (q.queryKey[0] === "bill" && q.queryKey[1] === bill.id) });
  const creating = useIsMutating({ mutationKey: ["library_create"] });
  const waiting = fetching + creating > 0;
  const c = useTranslations("common");
  const tp = useTranslations("printPreview");

  /** Every line and header field checked before anything is sent. */
  const checkAll = () => checks.validate({ doctor, referred_by: referredBy, bill_date: billDate, lines, reason }) !== null;

  const save = useMutation({
    mutationFn: async () => {
      const items = lines.map(toPayloadLine);
      if (amend)
        return rpc<Bill>("amend_bill", {
          p_bill_id: bill.id,
          p_items: items,
          p_reason: reason,
          p_header: { doctor_id: doctor?.id ?? null, referred_by_text: referredBy, bill_date: billDate },
        });
      return rpc<Bill>("save_bill", {
        p_bill_id: bill.id,
        p_header: { doctor_id: doctor?.id ?? null, referred_by_text: referredBy, tax_inclusive: taxInclusive, bill_date: billDate },
        p_items: items,
        p_version: bill.version,
      });
    },
    onSuccess: (b) => {
      void queryClient.invalidateQueries({ queryKey: ["bill", bill.id] });
      if (amend) {
        saved(t("amended"));
        onAmended?.();
      } else saved(t("draftSaved"));
      router.refresh();
      return b;
    },
    onError: (e) => {
      if (asAppError(e).code === "batch_required") return checks.setError("lines.0.batch_id", "errors.batch_required");
      failed(e);
    },
  });

  // Saves what is on screen (skipping untouched empty lines) plus extra lines; used by the
  // final-bill tools before they change the bill on the server.
  async function saveWith(extra: SuggestedLine[] = []): Promise<Bill> {
    const typed = lines.filter((l) => l.description.trim() || l.rate_paise !== null).map(toPayloadLine);
    const b = await rpc<Bill>("save_bill", {
      p_bill_id: bill.id,
      p_header: { doctor_id: doctor?.id ?? null, referred_by_text: referredBy, tax_inclusive: taxInclusive, bill_date: billDate },
      p_items: [...typed, ...extra],
      p_version: bill.version,
    });
    void queryClient.invalidateQueries({ queryKey: ["bill", bill.id] });
    router.refresh();
    return b;
  }

  async function saveThen(next?: (b: Bill) => void) {
    if (!checkAll()) return;
    try {
      const b = await save.mutateAsync();
      // save_bill's card has no patient credit: keep the one the page loaded (get_bill), or Finalize
      // never offers "Use advance" and asks for money the patient already paid (05/12/2026).
      next?.({ ...b, patient_credit_paise: b.patient_credit_paise ?? bill.patient_credit_paise });
    } catch {
      // toast shown by onError
    }
  }

  const discard = useMutation({
    mutationFn: () => rpc("discard_draft_bill", { p_bill_id: bill.id }),
    onSuccess: () => {
      saved(t("discarded"));
      router.push(`/patients/${bill.patient_id}`);
    },
    onError: failed,
  });

  return (
    <div className="flex flex-col gap-4">
      {(
        <Card className="grid gap-4 sm:grid-cols-4">
          <Field label={t("billDate")} hint={t("billDateHint")} error={checks.error("bill_date")}>
            {(a) => <DatePicker {...a} value={billDate} clearTo={billDate} onChange={(v) => (setBillDate(v), checks.clear("bill_date"))} />}
          </Field>
          <Field label={t("doctor")} error={checks.error("doctor")}>{(a) => <LibraryCombobox {...a} kind="doctor" value={doctor} onChange={setDoctor} />}</Field>
          <Field label={t("referredBy")} error={checks.error("referred_by")}>
            {(a) => <Input {...a} maxLength={120} value={referredBy} onChange={(e) => (setReferredBy(e.target.value), checks.clear("referred_by"))} />}
          </Field>
          {!amend && (
            <Checkbox className="self-end" label={t("taxInclusive")} hint={t("taxInclusiveHint")} checked={taxInclusive} onChange={(e) => setTaxInclusive(e.target.checked)} />
          )}
        </Card>
      )}

      {bill.bill_type === "final_bill" && !amend && <FinalBillTools bill={bill} saveWith={saveWith} />}

      {carried.length > 0 && (
        <Card>
          <h2 className="mb-2 font-semibold">{t("carriedIn")}</h2>
          <ul className="flex flex-col gap-1 text-[0.95rem]">
            {carried.map((c) => (
              <li key={c.id} className="flex justify-between gap-3">
                <span>
                  {c.description}
                  {c.carried_from_bill_no && <span className="ml-2 text-[0.9rem] text-text-secondary">{t("carriedFromBill", { no: c.carried_from_bill_no })}</span>}
                </span>
                <span className="tabular-nums">{formatINR(c.total_paise)}</span>
              </li>
            ))}
          </ul>
        </Card>
      )}

      {bargainBp !== null && (
        <p className="flex items-start gap-2 rounded-xl border border-border px-3 py-2 text-[0.95rem]" data-testid="discount-rule">
          <BadgePercent aria-hidden className="mt-0.5 size-4 shrink-0 text-text-secondary" />
          <span>
            {maxBp !== null
              ? t("discountRule", { bargain: pct(bargainBp), max: pct(maxBp) })
              : t("discountRuleAdmin", { bargain: pct(bargainBp), max: pct(rules.data!.receptionist_max_discount_bp) })}
          </span>
        </p>
      )}

      <ol className="flex flex-col gap-3">
        {lines.map((l, i) => {
          const p = previews[i]!;
          // This line's discount against the bargain guide and reception's limit, in rupees.
          const gross = p.result?.grossPaise ?? 0;
          const given = p.result?.discountPaise ?? 0;
          const bargainPaise = bargainBp !== null ? Math.floor((gross * bargainBp) / 10000) : null;
          const maxPaise = maxBp !== null ? Math.floor((gross * maxBp) / 10000) : null;
          return (
            <li key={l.key}>
              <Card className="grid gap-3 md:grid-cols-12 md:items-end">
                {l.kind === "pharmacy" ? (
                  <MedicinePicker line={l} update={(patch) => update(l.key, patch)} errorOf={(f) => lineError(i, f)} />
                ) : (
                  <Field label={t("item")} className="md:col-span-4">
                    {(a) => (
                      <LibraryCombobox
                        {...a}
                        kind="service"
                        allowCreate
                        createDefaults={{ price_paise: l.rate_paise ?? 0 }}
                        value={l.service}
                        onChange={(s) => {
                          const d = (s?.defaults ?? {}) as { price_paise?: number; gst_rate_bp?: number; sac?: string | null; category_id?: string | null };
                          update(l.key, (cur) => ({
                            service: s,
                            description: s ? s.label : cur.description,
                            // A service added on the fly has no price yet: keep the rate typed meanwhile.
                            rate_paise: s && d.price_paise ? d.price_paise : cur.rate_paise,
                            gst_rate_bp: s ? (d.gst_rate_bp ?? 0) : cur.gst_rate_bp,
                            hsn_sac: s ? (d.sac ?? "") : cur.hsn_sac,
                            category: s && d.category_id ? item(d.category_id, s.subtitle?.split(" · ")[0] ?? "") : cur.category,
                          }));
                        }}
                      />
                    )}
                  </Field>
                )}
                <Field
                  label={t("description")}
                  className="md:col-span-4"
                  error={lineError(i, "description") ?? (!l.description.trim() && l.rate_paise !== null ? t("needDescription") : undefined)}
                >
                  {(a) => <Input {...a} maxLength={300} value={l.description} onChange={(e) => update(l.key, { description: e.target.value })} />}
                </Field>
                {l.kind !== "pharmacy" && (
                  <Field label={t("category")} className="md:col-span-4">
                    {(a) => <LibraryCombobox id={a.id} kind="bill_category" value={l.category} onChange={(c) => update(l.key, { category: c })} />}
                  </Field>
                )}
                <Field label={t("rate")} className="md:col-span-2" error={lineError(i, "rate_paise")}>
                  {(a) => <MoneyInput {...a} value={l.rate_paise} onChange={(v) => update(l.key, { rate_paise: v })} />}
                </Field>
                <Field label={t("qty")} className="md:col-span-1" error={lineError(i, "qty") ?? (p.error === "invalid_quantity" ? t("badQty") : undefined)}>
                  {(a) => <Input {...a} inputMode="decimal" value={l.qty} onChange={(e) => update(l.key, { qty: e.target.value })} />}
                </Field>
                <Field
                  label={t("discount")}
                  className="md:col-span-3"
                  error={
                    lineError(i, "discount_amount") ??
                    lineError(i, "discount_percent") ??
                    (p.error === "discount_exceeds_gross" ? t("discountTooBig") : undefined)
                  }
                >
                  {(a) => (
                    <div className="flex flex-col gap-1">
                      <div className="flex gap-2">
                        {/* ₹ amount or % of the line: two plain buttons, the chosen one filled. */}
                        <div role="group" aria-label={t("discountUnit")} className="flex shrink-0 overflow-hidden rounded-xl border border-border">
                          {(["amount", "percent"] as const).map((u) => (
                            <button
                              key={u}
                              type="button"
                              aria-pressed={l.discount_type === u}
                              aria-label={t(`discountIn.${u}`)}
                              onClick={() => update(l.key, { discount_type: u as DiscountType })}
                              className={cn(
                                "min-h-9 min-w-9 px-2.5 font-medium",
                                l.discount_type === u ? "bg-primary text-primary-foreground" : "text-text-secondary hover:bg-accent",
                              )}
                            >
                              {u === "amount" ? "₹" : "%"}
                            </button>
                          ))}
                        </div>
                        {l.discount_type === "amount" ? (
                          <MoneyInput {...a} value={l.discount_amount} onChange={(v) => update(l.key, { discount_amount: v })} />
                        ) : (
                          <Input {...a} inputMode="decimal" value={l.discount_percent} onChange={(e) => update(l.key, { discount_percent: e.target.value })} />
                        )}
                      </div>
                      {gross > 0 && bargainPaise !== null && (
                        <p
                          className={cn("text-[0.85rem]", given > bargainPaise ? "font-medium text-bad-text" : "text-text-secondary")}
                          data-testid="discount-guide"
                        >
                          {given > bargainPaise
                            ? t("discountAboveBargain", { bargain: pct(bargainBp!), amount: formatINR(bargainPaise) })
                            : t("discountGuide", { bargain: formatINR(bargainPaise) })}
                          {maxPaise !== null && ` · ${t("discountMax", { amount: formatINR(maxPaise), max: pct(maxBp!) })}`}
                        </p>
                      )}
                    </div>
                  )}
                </Field>
                <Field label={t("gst")} className="md:col-span-2">
                  {(a) => (
                    <Select {...a} value={String(l.gst_rate_bp)} onChange={(e) => update(l.key, { gst_rate_bp: Number(e.target.value) })}>
                      {[...new Set([...GST_RATES_BP, l.gst_rate_bp])].map((bp) => (
                        <option key={bp} value={bp}>
                          {bp / 100}%
                        </option>
                      ))}
                    </Select>
                  )}
                </Field>
                <Field
                  label={l.kind === "pharmacy" ? t("hsn") : t("hsnSac")}
                  className="md:col-span-2"
                  hint={l.kind === "pharmacy" ? t("hsnHint") : undefined}
                  error={lineError(i, "hsn_sac")}
                >
                  {(a) => (
                    <Input {...a} inputMode="numeric" maxLength={8} value={l.hsn_sac} onChange={(e) => update(l.key, { hsn_sac: e.target.value.replace(/\D/g, "") })} />
                  )}
                </Field>
                <div className="flex items-end justify-between gap-2 md:col-span-2">
                  <div className="text-right">
                    <p className="text-[0.9rem] text-text-secondary">{t("lineTotal")}</p>
                    <p className="text-lg font-semibold tabular-nums">{p.result ? formatINR(p.result.totalPaise) : "—"}</p>
                    {p.result && p.result.taxPaise > 0 && (
                      <p className="text-[0.9rem] text-text-secondary tabular-nums">
                        {t("taxSplit", { cgst: formatINR(p.result.cgstPaise), sgst: formatINR(p.result.sgstPaise) })}
                      </p>
                    )}
                  </div>
                  <Button variant="ghost" aria-label={t("removeLine", { n: i + 1 })} onClick={() => setLines((ls) => ls.filter((x) => x.key !== l.key))} disabled={lines.length === 1}>
                    <Trash2 aria-hidden />
                    {t("remove")}
                  </Button>
                </div>
              </Card>
            </li>
          );
        })}
      </ol>
      <Button variant="secondary" className="self-start" onClick={() => (setLines((ls) => [...ls, emptyLine(lineKind)]), checks.clear("lines"))}>
        <CirclePlus aria-hidden />
        {t("addLine")}
      </Button>
      {checks.error("lines") && (
        <p role="alert" className="text-bad-text">
          {checks.error("lines")}
        </p>
      )}

      <Card className="ml-auto grid w-full max-w-md grid-cols-2 gap-y-1 tabular-nums">
        <span className="text-text-secondary">{t("gross")}</span>
        <span className="text-right">{formatINR(totals.grossPaise)}</span>
        <span className="text-text-secondary">{t("discountTotal")}</span>
        <span className="text-right">−{formatINR(totals.discountPaise)}</span>
        <span className="text-text-secondary">{t("taxable")}</span>
        <span className="text-right">{formatINR(totals.taxablePaise)}</span>
        <span className="text-text-secondary">{t("cgst")}</span>
        <span className="text-right">{formatINR(totals.cgstPaise)}</span>
        <span className="text-text-secondary">{t("sgst")}</span>
        <span className="text-right">{formatINR(totals.sgstPaise)}</span>
        {bill.carried_in_paise > 0 && (
          <>
            <span className="text-text-secondary">{t("carriedInTotal")}</span>
            <span className="text-right">{formatINR(bill.carried_in_paise)}</span>
          </>
        )}
        <span className="mt-1 border-t border-border pt-1 text-lg font-semibold">{t("total")}</span>
        <span className="mt-1 border-t border-border pt-1 text-right text-lg font-semibold">{formatINR(totals.totalPaise + bill.carried_in_paise)}</span>
        <span className="col-span-2 text-[0.9rem] text-text-secondary">{t("previewNote")}</span>
      </Card>

      {/* The bill's buttons stay in reach at the bottom of the screen while the lines scroll. */}
      {amend ? (
        <StickyActions className="items-end">
          <Field label={t("amendReason")} className="min-w-72" error={checks.error("reason")}>
            {(a) => <Input {...a} maxLength={300} value={reason} onChange={(e) => (setReason(e.target.value), checks.clear("reason"))} />}
          </Field>
          <Button disabled={save.isPending || waiting} onClick={() => checkAll() && save.mutate()}>
            <Save aria-hidden />
            {t("saveAmendment")}
          </Button>
        </StickyActions>
      ) : (
        <StickyActions>
          <Button variant="ghost" disabled={discard.isPending} onClick={() => discard.mutate()}>
            <X aria-hidden />
            {t("discardDraft")}
          </Button>
          <Button variant="secondary" disabled={save.isPending || waiting} onClick={() => checkAll() && save.mutate()}>
            <Save aria-hidden />
            {t("saveDraft")}
          </Button>
          {onPreview && (
            <Button variant="secondary" disabled={save.isPending || waiting} onClick={() => void saveThen(onPreview)}>
              <Eye aria-hidden />
              {tp("button")}
            </Button>
          )}
          <Button disabled={save.isPending || waiting} onClick={() => void saveThen(onFinalize)}>
            <CheckCheck aria-hidden />
            {waiting ? c("loading") : t("finalize")}
          </Button>
        </StickyActions>
      )}

    </div>
  );
}
