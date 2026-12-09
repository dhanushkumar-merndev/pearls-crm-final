"use client";

import { useInfiniteQuery } from "@tanstack/react-query";
import { Pencil } from "lucide-react";
import Link from "next/link";
import { useTranslations } from "next-intl";
import { useState } from "react";
import { formatDateTime, formatINR } from "@pearl/shared";
import { PaidBills, type PaymentRef, type TimelineItem } from "@/components/patients/timeline-event";
import { Button } from "@/components/ui/button";
import { Dialog } from "@/components/ui/dialog";
import { Card, CardTitle } from "@/components/ui/card";
import { LoadMore } from "@/components/ui/load-more";
import { RowSkeletons } from "@/components/ui/skeletons";
import { StatusBadge } from "@/components/ui/status-badge";
import { EmptyRow, Table, TD, TH, THead, TR } from "@/components/ui/table";
import { rpc } from "@/lib/rpc";
import { useMe } from "@/lib/use-me";
import { cn } from "@/lib/utils";
import { EditPaymentDialog } from "./edit-payment-dialog";

/**
 * Patient file → Bills: every payment, advance and refund (newest first) with its mode and the
 * bills it paid. Same feed as the timeline (patient_timeline, kind "payment"), keyset-paged.
 */
export function PaymentHistory({ patientId }: { patientId: string }) {
  const t = useTranslations("patientFile.payments");
  const line = useTranslations("patientFile.line");
  const tp = useTranslations("editPayment");
  const me = useMe();
  // Edit a payment's mode / amount / reference (owner 09/12/2026): reception + admin.
  const canEdit = me?.role === "admin" || me?.role === "receptionist";
  const [editing, setEditing] = useState<string | null>(null);
  const list = useInfiniteQuery({
    queryKey: ["patient_timeline", patientId, "payment"],
    initialPageParam: null as string | null,
    queryFn: ({ pageParam }) =>
      rpc<{ items: TimelineItem[]; next_cursor: string | null }>("patient_timeline", {
        p_patient_id: patientId,
        p_kinds: ["payment"],
        p_cursor: pageParam,
        p_limit: 25,
      }),
    getNextPageParam: (last) => last.next_cursor,
    staleTime: 0,
  });
  const rows = (list.data?.pages.flatMap((p) => p.items) ?? []).map((e) => ({ at: e.at, p: e.ref as unknown as PaymentRef }));
  return (
    <Card className="flex flex-col gap-3" data-testid="payment-history">
      <CardTitle>{t("title")}</CardTitle>
      <Table>
        <THead>
          <tr>
            <TH>{t("date")}</TH>
            <TH>{t("what")}</TH>
            <TH>{t("mode")}</TH>
            <TH>{t("for")}</TH>
            <TH className="text-right">{t("amount")}</TH>
            {canEdit && <TH className="w-12"><span className="sr-only">{tp("edit")}</span></TH>}
          </tr>
        </THead>
        <tbody>
          {list.isPending && <RowSkeletons asRow rows={2} cols={canEdit ? 6 : 5} />}
          {list.data && rows.length === 0 && <EmptyRow colSpan={canEdit ? 6 : 5}>{t("none")}</EmptyRow>}
          {rows.map(({ at, p }) => (
            <TR key={p.payment_id} className={cn(p.cancelled && "text-text-secondary")}>
              <TD className="whitespace-nowrap">{formatDateTime(new Date(at))}</TD>
              <TD>
                <span className={cn(p.cancelled && "line-through")}>{p.emi_part ? t(`part.${p.emi_part}`) : t(`kind.${p.kind}`)}</span>
                {p.cancelled && <StatusBadge kind="critical" label={line("cancelled")} className="ml-2" />}
                {p.receipt_id && (
                  <a className="block text-[0.9rem] text-link underline-offset-4 hover:underline" href={`/print/receipt/${p.receipt_id}`} target="_blank" rel="noopener">
                    {p.receipt_no}
                  </a>
                )}
                {p.note && <span className="block text-[0.9rem] text-text-secondary">{p.note}</span>}
              </TD>
              <TD>
                {p.mode ?? "—"}
                {p.reference && <span className="block text-[0.9rem] text-text-secondary">{line("ref", { ref: p.reference })}</span>}
              </TD>
              <TD>
                <PaidTowards p={p} patientId={patientId} />
              </TD>
              <TD className={cn("text-right tabular-nums", p.cancelled && "line-through")}>
                {p.kind === "refund" ? `−${formatINR(p.amount_paise)}` : formatINR(p.amount_paise)}
              </TD>
              {canEdit && (
                <TD className="text-right">
                  {!p.cancelled && (
                    <Button
                      variant="ghost"
                      size="icon"
                      aria-label={`${tp("edit")} ${formatINR(p.amount_paise)} · ${p.mode ?? ""}`}
                      title={tp("edit")}
                      onClick={() => setEditing(p.payment_id)}
                    >
                      <Pencil aria-hidden />
                    </Button>
                  )}
                </TD>
              )}
            </TR>
          ))}
        </tbody>
      </Table>
      <LoadMore hasMore={list.hasNextPage} loading={list.isFetchingNextPage} onClick={() => void list.fetchNextPage()} />
      <Dialog open={editing !== null} onOpenChange={(o) => !o && setEditing(null)}>
        {editing && <EditPaymentDialog paymentId={editing} onDone={() => setEditing(null)} />}
      </Dialog>
    </Card>
  );
}

/** What a payment went to: its bills, else the treatment / IP stay it is for, else kept as advance. */
function PaidTowards({ p, patientId }: { p: PaymentRef; patientId: string }) {
  const t = useTranslations("patientFile.payments");
  if (p.bills.length > 0) return <PaidBills bills={p.bills} />;
  const link = "text-link underline-offset-4 hover:underline";
  const prefix = p.kind === "refund" ? "refundFrom" : "advanceFor";
  if (p.treatment_id && p.treatment)
    return t.rich(prefix, {
      what: p.treatment,
      a: (chunks) => (
        <Link className={link} href={`/patients/${patientId}?tab=care#treatment-${p.treatment_id}`}>
          {chunks}
        </Link>
      ),
    });
  if (p.admission_id && p.ip_number)
    return t.rich(prefix, {
      what: t("ip", { no: p.ip_number }),
      a: (chunks) => (
        <Link className={link} href={`/admissions/${p.admission_id}`}>
          {chunks}
        </Link>
      ),
    });
  return p.kind === "advance" ? t("keptAsAdvance") : "—";
}
