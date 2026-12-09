import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { getTranslations } from "next-intl/server";
import { formatDate, formatDateTime } from "@pearl/shared";
import { getSupabaseServer } from "@/lib/supabase/server";
import { Letterhead, type Clinic } from "../../../letterhead";
import { CopyLabel } from "../../../copy-choice";
import { PrintToolbar } from "../../../print-toolbar";

export const metadata: Metadata = { title: "Print discharge summary" };
export const dynamic = "force-dynamic";

interface PrintSummary {
  kind?: "ip" | "op";
  status: "draft" | "finalized" | "cancelled";
  copy: "original" | "duplicate" | "draft";
  header: Clinic;
  patient_strip: {
    full_name: string;
    uhid: string;
    gender: string;
    age: number | null;
    phone: string | null;
    address: string;
    /** Missing on summaries frozen before OP summaries existed (all IP). */
    kind?: "ip" | "op";
    doctor?: string | null;
    visit_date?: string;
    treatment?: string | null;
    ip_number: string;
    admitted_at: string;
    discharged_at: string | null;
    surgery_at: string | null;
    procedures: string[];
    anaesthesia: string | null;
    diagnosis: string | null;
    surgeons?: string | null;
    signature?: {
      name: string | null;
      qualification: string | null;
      designation: string | null;
      reg_council: string | null;
      reg_number: string | null;
    };
  };
  body: {
    sections: { key: string; title: string; body: string }[];
    medications: {
      name: string;
      dose: string;
      frequency: string;
      duration: string;
      instructions: string;
    }[];
    follow_up_note: string;
    follow_up_days: number | null;
    vars: Record<string, string>;
  };
}

/** A4 discharge summary: letterhead on every page, frozen text, signature block (PLAN.md A3). */
export default async function PrintDischargePage({
  params,
  searchParams,
}: {
  params: Promise<{ id: string }>;
  searchParams: Promise<{ preview?: string }>;
}) {
  const { id } = await params;
  // ?preview=1: shown inside the app's Preview pop-up. Not a printed copy, so it isn't counted
  // (the next real print stays the Original) and there is no Close / Print bar.
  const preview = (await searchParams).preview === "1";
  if (!/^[0-9a-f-]{36}$/.test(id)) notFound();
  const t = await getTranslations("printDischarge");
  const g = await getTranslations("patientForm.genders");
  const supabase = await getSupabaseServer();
  const { data, error } = await supabase.rpc("discharge_print_data", { p_id: id, p_count: !preview });
  if (error || !data) notFound();
  const d = data as PrintSummary;
  // The signing doctor's signature image (uploaded on the doctor's page): a 5-minute link, or none.
  let signatureUrl: string | null = null;
  try {
    const { data: fileId } = await supabase.rpc("discharge_signature_file", { p_id: id });
    if (typeof fileId === "string") {
      const { data: links } = await supabase.functions.invoke("files-sign", {
        body: { op: "get", file_ids: [fileId] },
      });
      signatureUrl = (links as { urls?: Record<string, string> } | null)?.urls?.[fileId] ?? null;
    }
  } catch {
    signatureUrl = null;
  }
  const p = d.patient_strip;
  const sig = p.signature;
  const followUp = d.body.vars.follow_up_date;
  // OP (a day procedure or visit): the visit date and doctor instead of the stay's lines.
  const op = (p.kind ?? d.kind) === "op";
  return (
    <>
      {!preview && <PrintToolbar copy={d.copy === "draft" ? null : d.copy} />}
      <div className="sheet">
        {d.copy === "draft" && <div className="stamp">{t("draft")}</div>}
        <table className="pages">
          <thead>
            <tr>
              <td>
                <Letterhead clinic={d.header} />
              </td>
            </tr>
          </thead>
          <tbody>
            <tr>
              <td>
                <div className="doc-title dc-title">
                  {d.copy !== "draft" && (
                    <span className="copy">
                      <CopyLabel initial={d.copy} labels={{ original: t("copy.original"), duplicate: t("copy.duplicate") }} />
                    </span>
                  )}
                  {t("title")}
                </div>
                {/* The owner's layout (04/12/2026): name, age, sex, IP number, admission and discharge
                    dates and the surgeons first, each on its own labelled line. */}
                <dl className="dc-head" data-testid="discharge-head">
                  <div className="wide">
                    <dt>{t("patientName")}</dt>
                    <dd className="dc-name">
                      {[p.gender === "male" || p.gender === "female" ? t(`salutation.${p.gender}`) : null, p.full_name]
                        .filter(Boolean)
                        .join(" ")}
                    </dd>
                  </div>
                  <div>
                    <dt>{t("age")}</dt>
                    <dd>{p.age !== null ? t("ageYears", { n: p.age }) : "—"}</dd>
                  </div>
                  <div>
                    <dt>{t("sex")}</dt>
                    <dd>{g(p.gender || "unknown")}</dd>
                  </div>
                  {op ? (
                    <>
                      <div>
                        <dt>{t("visitType")}</dt>
                        <dd>{t("opVisit")}</dd>
                      </div>
                      <div>
                        <dt>{t("visitDate")}</dt>
                        <dd>{p.visit_date ? formatDate(new Date(p.visit_date)) : "—"}</dd>
                      </div>
                      {(p.signature?.name ?? p.doctor ?? d.body.vars.doctor) && (
                        <div className="wide">
                          <dt>{t("doctor")}</dt>
                          <dd>{p.signature?.name ?? p.doctor ?? d.body.vars.doctor}</dd>
                        </div>
                      )}
                    </>
                  ) : (
                    <>
                      <div>
                        <dt>{t("ipNumber")}</dt>
                        <dd>{p.ip_number}</dd>
                      </div>
                      <div>
                        <dt>{t("uhid")}</dt>
                        <dd>{p.uhid}</dd>
                      </div>
                      <div>
                        <dt>{t("admissionDate")}</dt>
                        <dd>{formatDateTime(new Date(p.admitted_at))}</dd>
                      </div>
                      <div>
                        <dt>{t("dischargeDate")}</dt>
                        <dd>{p.discharged_at ? formatDateTime(new Date(p.discharged_at)) : "—"}</dd>
                      </div>
                      {(p.surgeons || d.body.vars.surgeons) && (
                        <div className="wide">
                          <dt>{t("surgeon")}</dt>
                          <dd>{(p.surgeons ?? d.body.vars.surgeons ?? "").split(", ").join(" / ")}</dd>
                        </div>
                      )}
                    </>
                  )}
                  {op && (
                    <div>
                      <dt>{t("uhid")}</dt>
                      <dd>{p.uhid}</dd>
                    </div>
                  )}
                  {!op && p.surgery_at && (
                    <div>
                      <dt>{t("surgery")}</dt>
                      <dd>{formatDateTime(new Date(p.surgery_at))}</dd>
                    </div>
                  )}
                  {p.procedures?.length > 0 && (
                    <div className="wide">
                      <dt>{t("procedure")}</dt>
                      <dd>{p.procedures.join(", ")}</dd>
                    </div>
                  )}
                  {p.anaesthesia && (
                    <div>
                      <dt>{t("anaesthesia")}</dt>
                      <dd>{p.anaesthesia}</dd>
                    </div>
                  )}
                </dl>

                {d.body.sections.map((s) => (
                  <div key={s.key} className="summary-section">
                    <h2>{s.title}</h2>
                    <p>{s.body}</p>
                  </div>
                ))}

                {d.body.medications.length > 0 && (
                  <div className="summary-section">
                    <h2>{t("medications")}</h2>
                    <table className="meds">
                      <thead>
                        <tr>
                          <th>#</th>
                          <th>{t("med.name")}</th>
                          <th>{t("med.dose")}</th>
                          <th>{t("med.frequency")}</th>
                          <th>{t("med.duration")}</th>
                          <th>{t("med.instructions")}</th>
                        </tr>
                      </thead>
                      <tbody>
                        {d.body.medications.map((m, i) => (
                          <tr key={i}>
                            <td>{i + 1}</td>
                            <td>{m.name}</td>
                            <td>{m.dose}</td>
                            <td>{m.frequency}</td>
                            <td>{m.duration}</td>
                            <td>{m.instructions}</td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </div>
                )}

                {(followUp || d.body.follow_up_note) && (
                  <div className="summary-section">
                    <h2>{t("followUp")}</h2>
                    {followUp && <p>{t("followUpOn", { date: followUp })}</p>}
                    {d.body.follow_up_note && <p>{d.body.follow_up_note}</p>}
                  </div>
                )}

                <div className="signature">
                  <div>
                    {t("for")} {d.header?.name}
                  </div>
                  {signatureUrl ? (
                    // eslint-disable-next-line @next/next/no-img-element -- a short-lived private link, printed
                    <img className="sign-image" src={signatureUrl} alt={t("signatureAlt")} />
                  ) : (
                    <div className="space" />
                  )}
                  {sig?.name && <div>{sig.name}</div>}
                  {sig?.qualification && <div className="muted">{sig.qualification}</div>}
                  {sig?.designation && <div className="muted">{sig.designation}</div>}
                  {sig?.reg_number && (
                    <div className="muted">
                      {t("regNo")}: {[sig.reg_council, sig.reg_number].filter(Boolean).join(" ")}
                    </div>
                  )}
                </div>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </>
  );
}
