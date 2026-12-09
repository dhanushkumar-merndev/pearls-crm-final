"use client";

import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { CircleX, FileSpreadsheet, FileText, IndianRupee, Pencil, Printer, Wallet } from "lucide-react";
import Link from "next/link";
import { useRouter, useSearchParams } from "next/navigation";
import { useTranslations } from "next-intl";
import { Fragment, useState } from "react";
import { formatDateTime, formatINR } from "@pearl/shared";
import { BillEditor } from "@/components/bills/bill-editor";
import { EditPaymentDialog } from "@/components/bills/edit-payment-dialog";
import { NewBreakdownDialog } from "@/components/breakdown/new-breakdown-dialog";
import { StartSummaryDialog } from "@/components/discharge/start-summary-dialog";
import { useBillForLabel } from "@/components/bills/bill-for";
import { FinalizeDialog } from "@/components/bills/finalize-dialog";
import { PaymentDialog } from "@/components/bills/payment-dialog";
import { payable, type Bill } from "@/components/bills/types";
import { MoneyInput } from "@/components/forms/money-input";
import { PrintPreviewDialog } from "@/components/print-preview";
import { Button } from "@/components/ui/button";
import { Card, CardTitle } from "@/components/ui/card";
import { Dialog, DialogContent } from "@/components/ui/dialog";
import { DropdownMenuItem } from "@/components/ui/dropdown-menu";
import { Field, Textarea } from "@/components/ui/form";
import { MoreMenu } from "@/components/ui/more-menu";
import { DetailHeader, Page } from "@/components/ui/page";
import { StatusBadge } from "@/components/ui/status-badge";
import { Table, TD, TH, THead, TR } from "@/components/ui/table";
import { rpc } from "@/lib/rpc";
import { useMe } from "@/lib/use-me";
import { billBreakdown } from "@/lib/bill-breakdown";
import { applyAdvanceSchema } from "@/lib/schemas/billing";
import { reasonSchema } from "@/lib/schemas/clinical";
import { useFeedback } from "@/lib/use-feedback";
import { cn } from "@/lib/utils";
import { useZodForm } from "@/lib/use-zod-form";

/** One payment on this bill (bill_payments): the part that went to this bill, and the whole payment. */
interface BillPayment {
  payment_id: string;
  received_at: string;
  mode: string;
  reference: string | null;
  amount_paise: number;
  payment_paise: number;
  receipt_no: string | null;
  edits: number;
}

export function BillScreen({ initial }: { initial: Bill }) {
  const t = useTranslations("bill");
  const me = useMe();
  const router = useRouter();
  const forLabel = useBillForLabel();
  // Opened from a visit or the patient's Care tab: Back returns there (only paths inside this app).
  const backParam = useSearchParams().get("back");
  const back = backParam && backParam.startsWith("/") && !backParam.startsWith("//") ? backParam : null;
  const bill = useQuery({ queryKey: ["bill", initial.id], initialData: initial, queryFn: () => rpc<Bill>("get_bill", { p_bill_id: initial.id }) });
  const b = bill.data;
  const [amending, setAmending] = useState(false);
  const [dialog, setDialog] = useState<"pay" | "advance" | "cancel" | null>(null);
  const [finalizing, setFinalizing] = useState<Bill | null>(null);
  // The draft's version when Preview was pressed (it is saved first): the pop-up shows that version.
  const [previewing, setPreviewing] = useState<number | null>(null);
  const due = payable(b) - b.received_paise;

  const canPay = b.status === "finalized" && due > 0;
  const isAdmin = me?.role === "admin" && b.status === "finalized";
  // Reception and admin change a finalized bill with a reason (owner 04/12/2026); cancel stays admin.
  const canEdit = (me?.role === "admin" || me?.role === "receptionist") && b.status === "finalized";
  // A plain link: a prefetch would count as a print and make the next one a "Duplicate copy".
  const printLink = (primary: boolean) => (
    <Button asChild variant={primary ? "primary" : "secondary"}>
      <a href={`/print/bill/${b.id}`} target="_blank" rel="noopener">
        <Printer aria-hidden />
        {t("print")}
      </a>
    </Button>
  );

  return (
    <Page>
      <DetailHeader
        back={{ href: back ?? `/patients/${b.patient_id}${b.for && Object.keys(b.for).length ? "?tab=care" : "?tab=bills"}`, label: back ? t("back") : t("backTo", { name: b.patient }) }}
        title={
          <>
            {t(`type.${b.bill_type}`)} {b.bill_no && <span className="tabular-nums">· {b.bill_no}</span>}
          </>
        }
        badges={<StatusBadge kind={b.status === "finalized" ? "good" : b.status === "draft" ? "warning" : "critical"} label={t(`status.${b.status}`)} />}
        meta={
          <>
            {b.patient} · {b.uhid}
            {b.bill_at && ` · ${formatDateTime(new Date(b.bill_at))}`}
            {forLabel(b.for) && (
              <span className="mt-1 block font-medium text-foreground" data-testid="bill-for">
                {t("forLine", { what: forLabel(b.for)! })}
              </span>
            )}
          </>
        }
      />

      {b.status === "draft" ? (
        <BillEditor key={b.version} bill={b} onFinalize={setFinalizing} onPreview={(x) => setPreviewing(x.version)} />
      ) : amending ? (
        <BillEditor bill={b} amend onAmended={() => (setAmending(false), void bill.refetch())} />
      ) : (
        <>
          {/* Money still due: taking it is the main job; printing comes after. */}
          <div className="flex flex-wrap gap-2">
            {canPay && (
              <Button onClick={() => setDialog("pay")}>
                <IndianRupee aria-hidden />
                {t("addPayment")}
              </Button>
            )}
            {printLink(!canPay)}
            {b.status === "finalized" && b.bill_type !== "pharmacy_invoice" && <Paperwork bill={b} />}
            {canPay && (b.patient_credit_paise ?? 0) > 0 && (
              <Button variant="secondary" onClick={() => setDialog("advance")}>
                <Wallet aria-hidden />
                {t("useAdvanceButton", { amount: formatINR(b.patient_credit_paise ?? 0) })}
              </Button>
            )}
            {canEdit && (
              <Button variant="secondary" onClick={() => setAmending(true)}>
                <Pencil aria-hidden />
                {t("amend")}
              </Button>
            )}
            {isAdmin && (
              <MoreMenu>
                <DropdownMenuItem onSelect={() => setDialog("cancel")}>
                  <CircleX aria-hidden />
                  {t("cancelBill")}
                </DropdownMenuItem>
              </MoreMenu>
            )}
          </div>
          {b.status === "cancelled" && <Card role="status">{t("cancelledBecause", { reason: b.cancel_reason ?? "" })}</Card>}
          <BillView bill={b} />
        </>
      )}

      <Dialog open={dialog !== null} onOpenChange={(o) => !o && setDialog(null)}>
        {dialog === "pay" && (
          <PaymentDialog patientId={b.patient_id} bill={{ id: b.id, bill_no: b.bill_no, outstanding_paise: due }} onDone={() => (setDialog(null), void bill.refetch())} />
        )}
        {dialog === "advance" && <AdvanceDialog bill={b} due={due} onDone={() => (setDialog(null), void bill.refetch())} />}
        {dialog === "cancel" && <CancelDialog bill={b} onDone={() => (setDialog(null), router.refresh(), void bill.refetch())} />}
      </Dialog>
      <Dialog open={previewing !== null} onOpenChange={(o) => !o && setPreviewing(null)}>
        {previewing !== null && <PrintPreviewDialog kind="bill" id={b.id} stamp={previewing} />}
      </Dialog>
      <Dialog open={finalizing !== null} onOpenChange={(o) => !o && setFinalizing(null)}>
        {finalizing && <FinalizeDialog bill={finalizing} onDone={() => (setFinalizing(null), router.refresh(), void bill.refetch())} />}
      </Dialog>
    </Page>
  );
}

interface Paperwork {
  breakdowns: { id: string; bb_no: string | null; status: "draft" | "finalized"; total_paise: number }[];
  admission: { id: string; ip_number: string; status: string; summary: { id: string; status: string } | null } | null;
  /** OP bill (a visit or treatment session): its summary, or which visit a new one is for. */
  op: { visit_id: string | null; session_id: string | null; summary: { id: string; status: string } | null } | null;
}

/**
 * The papers that go with a surgery or final bill, right on the bill (owner, 17/11/2026: "hard to
 * find"): its breakdown bill for insurance and, for an IP stay, the discharge summary.
 */
function Paperwork({ bill: b }: { bill: Bill }) {
  const t = useTranslations("breakdown");
  const ti = useTranslations("ip");
  const [dialog, setDialog] = useState<"breakdown" | "summary" | null>(null);
  const papers = useQuery({ queryKey: ["bill_paperwork", b.id], queryFn: () => rpc<Paperwork>("bill_paperwork", { p_bill_id: b.id }) });
  if (!papers.data) return null;
  const bb = papers.data.breakdowns[0];
  const stay = papers.data.admission && papers.data.admission.status !== "cancelled" ? papers.data.admission : null;
  const op = papers.data.op;
  const summary = stay ? stay.summary : op?.summary;
  const canWrite = Boolean(stay || op);
  return (
    <>
      {bb ? (
        <Button asChild variant="secondary">
          <Link href={`/breakdown/${bb.id}`}>
            <FileSpreadsheet aria-hidden />
            {t("open", { no: bb.bb_no ?? t("draft") })}
          </Link>
        </Button>
      ) : (
        <Button variant="secondary" onClick={() => setDialog("breakdown")}>
          <FileSpreadsheet aria-hidden />
          {t("make")}
        </Button>
      )}
      {canWrite &&
        (summary ? (
          <Button asChild variant="secondary">
            <Link href={stay ? `/discharge/${summary.id}` : `/discharge/${summary.id}?back=${encodeURIComponent(`/bills/${b.id}`)}`}>
              <FileText aria-hidden />
              {ti("openSummary")}
            </Link>
          </Button>
        ) : (
          <Button variant="secondary" onClick={() => setDialog("summary")}>
            <FileText aria-hidden />
            {ti("writeSummary")}
          </Button>
        ))}
      <Dialog open={dialog !== null} onOpenChange={(o) => !o && setDialog(null)}>
        {dialog === "breakdown" && (
          <NewBreakdownDialog
            patientId={b.patient_id}
            preset={{ bill_id: b.id, treatment_id: b.treatment_id, admission_id: b.admission_id }}
            onDone={() => setDialog(null)}
          />
        )}
        {dialog === "summary" && stay && <StartSummaryDialog admissionId={stay.id} />}
        {dialog === "summary" && !stay && op && <StartSummaryDialog visitId={op.visit_id} sessionId={op.session_id} />}
      </Dialog>
    </>
  );
}

function BillView({ bill: b }: { bill: Bill }) {
  const t = useTranslations("bill");
  const me = useMe();
  const queryClient = useQueryClient();
  const payments = useQuery({
    queryKey: ["bill_payments", b.id, b.version, b.received_paise],
    queryFn: () => rpc<BillPayment[]>("bill_payments", { p_bill_id: b.id }),
  });
  // Edit a payment's mode / amount / reference (owner 09/12/2026): reception + admin.
  const canEditPay = me?.role === "admin" || me?.role === "receptionist";
  const [editing, setEditing] = useState<string | null>(null);
  const tp = useTranslations("editPayment");
  // Final bill: by category (only worth it with more than one); any bill: GST by rate.
  const { groups, byRate } = billBreakdown(b.items, { grouped: b.bill_type === "final_bill", otherLabel: t("otherCategory") });
  const grouped = b.bill_type === "final_bill" && groups.length > 1;
  return (
    <div className="flex flex-col gap-4">
      <Table>
        <THead>
          <tr>
            <TH>#</TH>
            <TH>{t("description")}</TH>
            <TH className="text-right">{t("rate")}</TH>
            <TH className="text-right">{t("qty")}</TH>
            <TH className="text-right">{t("discount")}</TH>
            <TH className="text-right">{t("gst")}</TH>
            <TH className="text-right">{t("amount")}</TH>
          </tr>
        </THead>
        <tbody>
          {groups.map((g) => (
            <Fragment key={g.name || "all"}>
              {/* Final bill: lines under their category with a subtotal (as on the printed bill). */}
              {grouped && (
                <TR className="bg-muted" data-testid="bill-group">
                  <TD colSpan={6} className="font-semibold">
                    {g.name}
                  </TD>
                  <TD className="text-right font-semibold tabular-nums">{formatINR(g.total_paise)}</TD>
                </TR>
              )}
              {g.items.map((i) => (
            <TR key={i.id}>
              <TD className="tabular-nums">{i.line_no}</TD>
              <TD>
                {i.description}
                {i.category && <span className="block text-[0.9rem] text-text-secondary">{i.category}</span>}
                {i.carried_from_bill_no && <span className="block text-[0.9rem] text-text-secondary">{t("carriedFromBill", { no: i.carried_from_bill_no })}</span>}
              </TD>
              <TD className="text-right tabular-nums">{formatINR(i.rate_paise)}</TD>
              <TD className="text-right tabular-nums">{Number(i.qty)}</TD>
              <TD className="text-right tabular-nums">
                {i.discount_paise > 0 ? (i.discount_type === "percent" ? `${i.discount_value / 100} %` : formatINR(i.discount_paise)) : "—"}
              </TD>
              <TD className="text-right tabular-nums">{i.gst_rate_bp / 100}%</TD>
              <TD className="text-right font-medium tabular-nums">{formatINR(i.total_paise)}</TD>
            </TR>
              ))}
            </Fragment>
          ))}
        </tbody>
      </Table>
      <BreakdownCards groups={grouped ? groups : []} byRate={byRate} />
      <div className="grid items-start gap-4 lg:grid-cols-2">
        <Card className="flex flex-col gap-2">
          <CardTitle>{t("payments")}</CardTitle>
          {payments.data?.length === 0 && <p className="text-text-secondary">{t("noPayments")}</p>}
          <ul className="flex flex-col gap-1" data-testid="bill-payments">
            {payments.data?.map((p) => (
              <li key={p.payment_id} className="flex items-center justify-between gap-3 tabular-nums">
                <span className="min-w-0">
                  {formatDateTime(new Date(p.received_at))} · {p.mode}
                  {p.reference ? ` · ${p.reference}` : ""}
                  {p.receipt_no && <span className="text-text-secondary"> · {p.receipt_no}</span>}
                  {p.edits > 0 && <span className="text-text-secondary"> · {tp("edited")}</span>}
                </span>
                <span className="flex shrink-0 items-center gap-1">
                  {formatINR(p.amount_paise)}
                  {canEditPay && (
                    <Button
                      variant="ghost"
                      size="icon"
                      aria-label={`${tp("edit")} ${formatINR(p.amount_paise)} · ${p.mode}`}
                      title={tp("edit")}
                      onClick={() => setEditing(p.payment_id)}
                    >
                      <Pencil aria-hidden />
                    </Button>
                  )}
                </span>
              </li>
            ))}
          </ul>
          <Dialog open={editing !== null} onOpenChange={(o) => !o && setEditing(null)}>
            {editing && (
              <EditPaymentDialog
                paymentId={editing}
                onDone={() => {
                  setEditing(null);
                  void queryClient.invalidateQueries({ queryKey: ["bill", b.id] });
                }}
              />
            )}
          </Dialog>
        </Card>
        <Card className="grid grid-cols-2 gap-y-1 tabular-nums">
          <span className="text-text-secondary">{t("gross")}</span>
          <span className="text-right">{formatINR(b.gross_paise)}</span>
          <span className="text-text-secondary">{t("discountTotal")}</span>
          <span className="text-right">−{formatINR(b.discount_paise)}</span>
          <span className="text-text-secondary">{t("cgst")}</span>
          <span className="text-right">{formatINR(b.cgst_paise)}</span>
          <span className="text-text-secondary">{t("sgst")}</span>
          <span className="text-right">{formatINR(b.sgst_paise)}</span>
          {b.round_off_paise !== 0 && (
            <>
              <span className="text-text-secondary">{t("roundOff")}</span>
              <span className="text-right">{formatINR(b.round_off_paise)}</span>
            </>
          )}
          {b.carried_in_paise > 0 && (
            <>
              <span className="text-text-secondary">{t("carriedInTotal")}</span>
              <span className="text-right">{formatINR(b.carried_in_paise)}</span>
            </>
          )}
          <span className="border-t border-border pt-1 text-lg font-semibold">{t("total")}</span>
          <span className="border-t border-border pt-1 text-right text-lg font-semibold">{formatINR(payable(b))}</span>
          <span className="text-text-secondary">{t("received")}</span>
          <span className="text-right">{formatINR(b.received_paise)}</span>
          {/* Money still due stands out in yellow (owner, 02/11/2026); nothing due stays plain. */}
          <span className={cn("font-semibold", payable(b) - b.received_paise > 0 && "text-status-warning")}>{t("balance")}</span>
          <span className={cn("text-right font-semibold", payable(b) - b.received_paise > 0 && "text-status-warning")} data-testid="bill-balance">
            {formatINR(payable(b) - b.received_paise)}
          </span>
        </Card>
      </div>
    </div>
  );
}

/** Where the total comes from: subtotals by category (final bill) and GST by rate. */
function BreakdownCards({ groups, byRate }: { groups: ReturnType<typeof billBreakdown>["groups"]; byRate: ReturnType<typeof billBreakdown>["byRate"] }) {
  const t = useTranslations("bill");
  if (groups.length === 0 && byRate.length === 0) return null;
  return (
    <div className="grid items-start gap-4 lg:grid-cols-2" data-testid="bill-breakdown">
      {groups.length > 0 && (
        <Card className="flex flex-col gap-2">
          <CardTitle>{t("categorySummary")}</CardTitle>
          <ul className="flex flex-col gap-1 tabular-nums">
            {groups.map((g) => (
              <li key={g.name} className="flex justify-between gap-3">
                <span>
                  {g.name} <span className="text-text-secondary">· {g.items.length}</span>
                </span>
                <span>{formatINR(g.total_paise)}</span>
              </li>
            ))}
          </ul>
        </Card>
      )}
      {byRate.length > 0 && (
        <Card className="flex flex-col gap-2">
          <CardTitle>{t("gstByRate")}</CardTitle>
          <Table>
            <THead>
              <tr>
                <TH>{t("gstRate")}</TH>
                <TH className="text-right">{t("taxable")}</TH>
                <TH className="text-right">{t("cgst")}</TH>
                <TH className="text-right">{t("sgst")}</TH>
              </tr>
            </THead>
            <tbody>
              {byRate.map((r) => (
                <TR key={r.rate_bp}>
                  <TD className="tabular-nums">{r.rate_bp / 100}%</TD>
                  <TD className="text-right tabular-nums">{formatINR(r.taxable_paise)}</TD>
                  <TD className="text-right tabular-nums">{formatINR(r.cgst_paise)}</TD>
                  <TD className="text-right tabular-nums">{formatINR(r.sgst_paise)}</TD>
                </TR>
              ))}
            </tbody>
          </Table>
        </Card>
      )}
    </div>
  );
}

function AdvanceDialog({ bill, due, onDone }: { bill: Bill; due: number; onDone: () => void }) {
  const t = useTranslations("bill");
  const { saved, failed } = useFeedback();
  const [amount, setAmount] = useState<number | null>(Math.min(due, bill.patient_credit_paise ?? 0));
  const [schema] = useState(() => applyAdvanceSchema(Math.min(due, bill.patient_credit_paise ?? 0)));
  const checks = useZodForm(schema);
  const apply = useMutation({
    mutationFn: (paise: number) => rpc("apply_advance", { p_bill_id: bill.id, p_amount_paise: paise }),
    onSuccess: () => {
      saved(t("advanceUsed"));
      onDone();
    },
    onError: failed,
  });
  return (
    <DialogContent
      title={t("useAdvance")}
      description={t("advanceAvailable", { amount: formatINR(bill.patient_credit_paise ?? 0) })}
      footer={
        <Button
          disabled={apply.isPending}
          onClick={() => {
            const d = checks.validate({ amount });
            if (d) apply.mutate(d.amount);
          }}
        >
          <Wallet aria-hidden />
          {t("useAdvance")}
        </Button>
      }
    >
      <Field label={t("amount")} error={checks.error("amount")}>
        {(a) => <MoneyInput {...a} value={amount} onChange={(v) => (setAmount(v), checks.clear("amount"))} />}
      </Field>
    </DialogContent>
  );
}

function CancelDialog({ bill, onDone }: { bill: Bill; onDone: () => void }) {
  const t = useTranslations("bill");
  const queryClient = useQueryClient();
  const { saved, failed } = useFeedback();
  const [reason, setReason] = useState("");
  const checks = useZodForm(reasonSchema);
  const cancel = useMutation({
    mutationFn: (r: string) => rpc("cancel_bill", { p_bill_id: bill.id, p_reason: r }),
    onSuccess: () => {
      saved(t("cancelled"));
      void queryClient.invalidateQueries({ queryKey: ["bills"] });
      onDone();
    },
    onError: failed,
  });
  return (
    <DialogContent
      title={t("cancelTitle", { no: bill.bill_no ?? "" })}
      description={t("cancelHint")}
      footer={
        <Button
          variant="danger"
          disabled={cancel.isPending}
          onClick={() => {
            const d = checks.validate({ reason });
            if (d) cancel.mutate(d.reason);
          }}
        >
          <CircleX aria-hidden />
          {t("cancelBill")}
        </Button>
      }
    >
      <Field label={t("reason")} error={checks.error("reason")}>
        {(a) => <Textarea {...a} rows={2} maxLength={300} value={reason} onChange={(e) => (setReason(e.target.value), checks.clear("reason"))} />}
      </Field>
    </DialogContent>
  );
}
