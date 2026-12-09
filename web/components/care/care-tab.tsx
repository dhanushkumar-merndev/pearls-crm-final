"use client";

import { useInfiniteQuery, useMutation, useQuery } from "@tanstack/react-query";
import { ClipboardList, FileText, Loader2, Receipt } from "lucide-react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { useTranslations } from "next-intl";
import { useCallback, useState } from "react";
import { formatDate, formatINR, formatTime } from "@pearl/shared";
import { AppointmentActions, type ApptCard } from "@/components/appointments/appointment-actions";
import { ApptStatusBadge } from "@/components/appointments/status";
import { PatientAdmissionsTab } from "@/components/admissions/patient-admissions-tab";
import { BillChip, type BillChipData } from "@/components/bills/bill-for";
import { StartSummaryDialog } from "@/components/discharge/start-summary-dialog";
import { StatTile } from "@/components/kpi/stat-tile";
import type { PatientHit } from "@/components/patients/patient-picker";
import { TreatmentsTab, type Treatment } from "@/components/treatments/treatments-tab";
import { Button } from "@/components/ui/button";
import { Dialog } from "@/components/ui/dialog";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { LoadMore } from "@/components/ui/load-more";
import { RowSkeletons } from "@/components/ui/skeletons";
import { EmptyRow, Table, TD, TH, THead, TR } from "@/components/ui/table";
import { newId, rpc } from "@/lib/rpc";
import { viewUrls } from "@/lib/upload";
import { useFeedback } from "@/lib/use-feedback";
import { useUrlParam } from "@/lib/use-url-param";

export const CARE_SECTIONS = ["treatments", "stays", "visits"] as const;
type CareSection = (typeof CARE_SECTIONS)[number];

/**
 * Patient file → Care (owner, 02/11/2026: one place instead of Appointments / Treatments / IP stays;
 * 05/12/2026: tabs like Bills): treatments and surgeries with their sessions, bills and money; IP stays;
 * every visit and booking. The chosen tab stays in the address (`?care=`).
 */
export function CareTab({ patient }: { patient: PatientHit }) {
  const t = useTranslations("care");
  const isSection = useCallback((v: string): v is CareSection => (CARE_SECTIONS as readonly string[]).includes(v), []);
  const [section, setSection] = useUrlParam<CareSection>("care", "treatments", isSection);
  return (
    <div className="flex flex-col gap-4">
      <CareTotals patientId={patient.id} />
      <Tabs value={section} onValueChange={(v) => isSection(v) && setSection(v)} className="flex flex-col gap-3">
        <TabsList aria-label={t("sectionsLabel")}>
          {CARE_SECTIONS.map((s) => (
            <TabsTrigger key={s} value={s}>
              {t(`sections.${s}`)}
            </TabsTrigger>
          ))}
        </TabsList>
        <TabsContent value="treatments" className="flex flex-col gap-3">
          <p className="text-[0.95rem] text-text-secondary">{t("treatmentsHint")}</p>
          <TreatmentsTab patient={patient} />
        </TabsContent>
        <TabsContent value="stays" className="flex flex-col gap-3">
          <PatientAdmissionsTab patient={patient} />
        </TabsContent>
        <TabsContent value="visits" className="flex flex-col gap-3">
          <p className="text-[0.95rem] text-text-secondary">{t("visitsHint")}</p>
          <PatientVisits patientId={patient.id} />
        </TabsContent>
      </Tabs>
    </div>
  );
}

/**
 * The money boxes of all the patient's treatments, like the Bills tab's (owner 09/12/2026). Same
 * numbers as each treatment card: amount = agreed price, or what is billed when that is more (a
 * cancelled treatment counts only its bills); paid; balance due. Same list as the Treatments tab.
 */
function CareTotals({ patientId }: { patientId: string }) {
  const t = useTranslations("care.kpi");
  const list = useQuery({
    queryKey: ["patient_treatments", patientId],
    queryFn: () => rpc<Treatment[]>("patient_treatments_list", { p_patient_id: patientId }),
    staleTime: 0,
  });
  if (!list.data || list.data.length === 0) return null;
  let total = 0;
  let paid = 0;
  let due = 0;
  let finance = 0;
  let sessions = 0;
  let done = 0;
  let open = 0;
  let counted = 0;
  for (const tr of list.data) {
    const billed = tr.billed_paise ?? 0;
    const agreed = tr.agreed_price_paise ?? (tr.pricing === "package" ? tr.package_price_paise : 0);
    total += tr.status === "cancelled" ? billed : Math.max(agreed, billed);
    paid += tr.paid_paise ?? 0;
    due += tr.due_paise ?? 0;
    finance += tr.emi_pending_paise ?? 0;
    if (tr.status !== "cancelled") {
      counted += 1;
      sessions += tr.sessions.filter((s) => s.status !== "skipped").length;
      done += tr.done_count;
    }
    if (tr.status === "active" || tr.status === "on_hold") open += 1;
  }
  return (
    <div className="grid grid-cols-2 gap-3 lg:grid-cols-4" data-testid="care-totals">
      <StatTile label={t("total")} value={formatINR(total)} hint={t("totalHint", { n: counted })} />
      <StatTile label={t("paid")} value={formatINR(paid)} />
      <StatTile
        label={t("due")}
        value={formatINR(due)}
        tone={due > 0 ? "warning" : undefined}
        hint={finance > 0 ? t("financeHint", { amount: formatINR(finance) }) : undefined}
      />
      <StatTile label={t("open")} value={String(open)} hint={t("sessionsHint", { done, total: sessions })} />
    </div>
  );
}

type VisitRow = ApptCard & {
  appt_date: string;
  visit_id: string | null;
  session?: { id: string; seq: number; treatment: string } | null;
  /** Missing until the care-links database update is online. */
  bills?: BillChipData[];
  documents?: { id: string; title: string; file_id: string }[];
};

const VISITED = new Set(["arrived", "with_doctor", "done"]);

/** Every booking and visit, newest first: what it was for, its prescriptions and bills, and its actions. */
function PatientVisits({ patientId }: { patientId: string }) {
  const t = useTranslations("care");
  const p = useTranslations("patientFile");
  const c = useTranslations("common");
  const tr = useTranslations("treatments");
  const router = useRouter();
  const { failed } = useFeedback();
  const back = `/patients/${patientId}?tab=care&care=visits`;
  const list = useInfiniteQuery({
    queryKey: ["patient_appointments", patientId],
    initialPageParam: null as string | null,
    queryFn: ({ pageParam }) =>
      rpc<{ items: VisitRow[]; next_cursor: string | null }>("patient_appointments", {
        p_patient_id: patientId,
        p_cursor: pageParam,
      }),
    getNextPageParam: (last) => last.next_cursor,
    staleTime: 0,
  });
  const items = list.data?.pages.flatMap((x) => x.items) ?? [];
  // The OP discharge summary each visit already has (owner, 17/11/2026: discharge summary for OP too).
  const ops = useQuery({
    queryKey: ["discharge_op_targets", patientId],
    queryFn: () =>
      rpc<{ visit_id: string | null; summary_id: string | null }[]>("discharge_op_targets", {
        p_patient_id: patientId,
      }),
    staleTime: 0,
  });
  const summaryFor = new Map(
    (ops.data ?? [])
      .filter((o) => o.visit_id && o.summary_id)
      .map((o) => [o.visit_id!, o.summary_id!]),
  );
  const [summaryFrom, setSummaryFrom] = useState<VisitRow | null>(null);
  const [billing, setBilling] = useState<string | null>(null);
  const makeBill = useMutation({
    mutationFn: (a: VisitRow) =>
      rpc<{ id: string }>("create_bill", {
        p_type: "procedure_receipt",
        p_patient_id: patientId,
        p_links: { appointment_id: a.id },
        p_client_id: newId(),
      }),
    onMutate: (a) => setBilling(a.id),
    onSuccess: (b) => router.push(`/bills/${b.id}?back=${encodeURIComponent(back)}`),
    onError: (e) => {
      setBilling(null);
      failed(e);
    },
  });
  const openDoc = async (fileId: string) => {
    try {
      const urls = await viewUrls([fileId]);
      if (urls[fileId]) window.open(urls[fileId], "_blank", "noopener");
    } catch (e) {
      failed(e);
    }
  };
  return (
    <div className="flex flex-col gap-3">
      <Table>
        <THead>
          <tr>
            <TH>{p("apptWhen")}</TH>
            <TH>{t("for")}</TH>
            <TH>{p("apptDoctor")}</TH>
            <TH>{c("status")}</TH>
            <TH>{t("rxAndBills")}</TH>
            <TH className="text-right">
              <span className="sr-only">{c("actions")}</span>
            </TH>
          </tr>
        </THead>
        <tbody>
          {list.isPending && <RowSkeletons asRow rows={3} cols={6} />}
          {list.isSuccess && items.length === 0 && (
            <EmptyRow colSpan={6}>{p("noAppointments")}</EmptyRow>
          )}
          {items.map((a) => (
            <TR key={a.id}>
              <TD className="whitespace-nowrap tabular-nums">
                {formatDate(new Date(a.appt_date))}{" "}
                {a.slot_start ? formatTime(new Date(a.slot_start)) : p("walkIn")}
              </TD>
              <TD>
                {a.session
                  ? `${a.session.treatment} — ${tr("sessionN", { n: a.session.seq })}`
                  : t("consultation")}
              </TD>
              <TD>{a.doctor ?? "—"}</TD>
              <TD>
                <ApptStatusBadge status={a.status} />
              </TD>
              <TD>
                <div className="flex flex-wrap items-center gap-1.5">
                  {(a.documents ?? []).map((d) => (
                    <Button
                      key={d.id}
                      variant="ghost"
                      onClick={() => void openDoc(d.file_id)}
                      aria-label={t("openDoc", { title: d.title })}
                    >
                      <FileText aria-hidden />
                      {d.title}
                    </Button>
                  ))}
                  {(a.bills ?? []).map((b) => (
                    <BillChip key={b.id} bill={b} back={back} />
                  ))}
                  {VISITED.has(a.status) && (a.bills ?? []).length === 0 && (
                    <Button
                      variant="ghost"
                      disabled={makeBill.isPending}
                      onClick={() => makeBill.mutate(a)}
                      aria-label={t("billVisit", { date: formatDate(new Date(a.appt_date)) })}
                    >
                      {billing === a.id ? (
                        <Loader2 aria-hidden className="animate-spin" />
                      ) : (
                        <Receipt aria-hidden />
                      )}
                      {tr("bill")}
                    </Button>
                  )}
                  {VISITED.has(a.status) &&
                    a.visit_id &&
                    ops.isSuccess &&
                    (() => {
                      const date = formatDate(new Date(a.appt_date));
                      const id = summaryFor.get(a.visit_id);
                      return id ? (
                        <Button asChild variant="ghost">
                          <Link
                            href={`/discharge/${id}?back=${encodeURIComponent(back)}`}
                            aria-label={t("openSummary", { date })}
                          >
                            <ClipboardList aria-hidden />
                            {t("summary")}
                          </Link>
                        </Button>
                      ) : (
                        <Button
                          variant="ghost"
                          onClick={() => setSummaryFrom(a)}
                          aria-label={t("newSummary", { date })}
                        >
                          <ClipboardList aria-hidden />
                          {t("summary")}
                        </Button>
                      );
                    })()}
                </div>
              </TD>
              <TD className="text-right">
                <AppointmentActions appt={a} />
              </TD>
            </TR>
          ))}
        </tbody>
      </Table>
      <LoadMore
        hasMore={list.hasNextPage}
        loading={list.isFetchingNextPage}
        onClick={() => void list.fetchNextPage()}
      />
      <Dialog open={summaryFrom !== null} onOpenChange={(o) => !o && setSummaryFrom(null)}>
        {summaryFrom && (
          <StartSummaryDialog
            visitId={summaryFrom.visit_id}
            sessionId={summaryFrom.session?.id ?? null}
          />
        )}
      </Dialog>
    </div>
  );
}
