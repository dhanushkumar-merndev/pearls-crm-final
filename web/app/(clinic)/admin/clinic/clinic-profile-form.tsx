"use client";

import { useMutation } from "@tanstack/react-query";
import { ImageUp, Save } from "lucide-react";
import { useRouter } from "next/navigation";
import { useTranslations } from "next-intl";
import { useState, type FormEvent } from "react";
import { ClinicMark } from "@/components/clinic-mark";
import { Button } from "@/components/ui/button";
import { Card, CardDescription, CardTitle } from "@/components/ui/card";
import { Field, Textarea } from "@/components/ui/form";
import { Input } from "@/components/ui/input";
import { PageHeader, useAdminBack } from "@/components/ui/page";
import { newId, rpc } from "@/lib/rpc";
import { getSupabaseBrowser } from "@/lib/supabase/client";
import { TERM_KINDS, clinicProfileSchema } from "@/lib/schemas/admin";
import { useFeedback } from "@/lib/use-feedback";
import { useZodForm } from "@/lib/use-zod-form";

export interface ClinicProfile {
  name: string;
  legal_name: string | null;
  branch_name: string | null;
  gstin: string | null;
  llpin: string | null;
  address_lines: string[];
  city: string | null;
  state: string | null;
  state_code: string | null;
  pincode: string | null;
  phones: string[];
  email: string | null;
  website: string | null;
  logo_path: string | null;
  letterhead_qr_url: string | null;
  signatory_label: string;
  terms: Record<string, string[]>;
}


/** Clinic details printed on every bill and summary. Nothing here is hard-coded anywhere else. */
export function ClinicProfileForm({ initial }: { initial: ClinicProfile | null }) {
  const t = useTranslations("clinic");
  const c = useTranslations("common");
  const adminBack = useAdminBack();
  const router = useRouter();
  const { saved, failed } = useFeedback();
  const [form, setForm] = useState({
    name: initial?.name ?? "",
    legal_name: initial?.legal_name ?? "",
    branch_name: initial?.branch_name ?? "",
    gstin: initial?.gstin ?? "",
    llpin: initial?.llpin ?? "",
    address: (initial?.address_lines ?? []).join("\n"),
    city: initial?.city ?? "",
    state: initial?.state ?? "",
    state_code: initial?.state_code ?? "",
    pincode: initial?.pincode ?? "",
    phones: (initial?.phones ?? []).join("\n"),
    email: initial?.email ?? "",
    website: initial?.website ?? "",
    letterhead_qr_url: initial?.letterhead_qr_url ?? "",
    signatory_label: initial?.signatory_label ?? "Authorized Signatory",
    logo_path: initial?.logo_path ?? null,
    terms: Object.fromEntries(TERM_KINDS.map((b) => [b, (initial?.terms?.[b] ?? []).join("\n")])) as Record<string, string>,
  });
  const checks = useZodForm(clinicProfileSchema);
  const set = (key: string, value: string) => {
    setForm((f) => ({ ...f, [key]: value }));
    checks.clear(key);
  };

  const upload = useMutation({
    mutationFn: async (file: File) => {
      if (!["image/png", "image/jpeg", "image/webp", "image/svg+xml"].includes(file.type)) throw new Error("file_type_not_allowed");
      if (file.size > 512 * 1024) throw new Error("file_too_large");
      const logo = await shrinkLogo(file);
      const ext = logo.type === "image/svg+xml" ? "svg" : logo.type.split("/")[1];
      const path = `clinic/logo-${newId()}.${ext}`;
      // Every logo gets a new name, so browsers may keep it for a year (it shows on every page).
      const { error } = await getSupabaseBrowser()
        .storage.from("public-assets")
        .upload(path, logo, { contentType: logo.type, cacheControl: "31536000" });
      if (error) throw error;
      return path;
    },
    onSuccess: (path) => setForm((f) => ({ ...f, logo_path: path })),
    onError: failed,
  });

  const save = useMutation({
    mutationFn: (profile: Record<string, unknown>) => rpc("save_clinic_profile", { p_profile: profile }),
    onSuccess: () => {
      saved();
      router.refresh();
    },
    onError: failed,
  });

  function submit(e: FormEvent) {
    e.preventDefault();
    const profile = checks.validate(form);
    if (profile) save.mutate(profile);
  }

  const text = (key: keyof typeof form, label: string, opts: { hint?: string; type?: string; max?: number } = {}) => (
    <Field label={label} hint={opts.hint} error={checks.error(key)}>
      {(a) => (
        <Input {...a} type={opts.type ?? "text"} maxLength={opts.max ?? 200} value={String(form[key] ?? "")} onChange={(e) => set(key, e.target.value)} />
      )}
    </Field>
  );

  return (
    <form onSubmit={submit} className="flex min-w-0 flex-col gap-5" noValidate>
      <PageHeader
        back={adminBack}
        title={t("title")}
        description={t("description")}
        actions={
          <Button type="submit" disabled={save.isPending}>
            <Save aria-hidden />
            {save.isPending ? c("saving") : c("save")}
          </Button>
        }
      />

      <Card className="flex flex-col gap-4">
        <CardTitle>{t("logo")}</CardTitle>
        <div className="flex flex-wrap items-center gap-4">
          <ClinicMark name={form.name || null} logoPath={form.logo_path} size={60} />
          <label className="inline-flex min-h-10 cursor-pointer items-center gap-2 rounded-full border border-border bg-secondary px-4 font-medium hover:bg-popover-accent">
            <ImageUp aria-hidden className="size-5" />
            {upload.isPending ? t("uploading") : t("chooseLogo")}
            <input
              type="file"
              accept="image/png,image/jpeg,image/webp,image/svg+xml"
              className="sr-only"
              onChange={(e) => {
                const file = e.target.files?.[0];
                if (file) upload.mutate(file);
                e.target.value = "";
              }}
            />
          </label>
          <CardDescription>{t("logoHint")}</CardDescription>
        </div>
      </Card>

      <Card className="grid gap-4 sm:grid-cols-2">
        <CardTitle className="sm:col-span-2">{t("identity")}</CardTitle>
        {text("name", t("name"), { hint: t("nameHint") })}
        {text("legal_name", t("legalName"))}
        {text("branch_name", t("branchName"), { hint: t("branchNameHint"), max: 120 })}
        {text("gstin", t("gstin"), { max: 15 })}
        {text("llpin", t("llpin"), { max: 20 })}
        {text("signatory_label", t("signatory"), { hint: t("signatoryHint"), max: 60 })}
        {text("letterhead_qr_url", t("qrUrl"), { hint: t("qrUrlHint"), type: "url", max: 300 })}
      </Card>

      <Card className="grid gap-4 sm:grid-cols-2">
        <CardTitle className="sm:col-span-2">{t("address")}</CardTitle>
        <Field label={t("addressLines")} hint={t("onePerLine")} error={checks.error("address")} className="sm:col-span-2">
          {(a) => <Textarea {...a} rows={3} value={form.address} onChange={(e) => set("address", e.target.value)} />}
        </Field>
        {text("city", t("city"), { max: 80 })}
        {text("state", t("state"), { max: 80 })}
        {text("state_code", t("stateCode"), { hint: t("stateCodeHint"), max: 2 })}
        {text("pincode", t("pincode"), { max: 6 })}
        <Field label={t("phones")} hint={t("onePerLine")} error={checks.error("phones")}>
          {(a) => <Textarea {...a} rows={2} value={form.phones} onChange={(e) => set("phones", e.target.value)} />}
        </Field>
        <div className="flex flex-col gap-4">
          {text("email", t("email"), { type: "email" })}
          {text("website", t("website"), { type: "url" })}
        </div>
      </Card>

      <Card className="flex flex-col gap-4">
        <CardTitle>{t("terms")}</CardTitle>
        <CardDescription>{t("termsHint")}</CardDescription>
        {TERM_KINDS.map((b) => (
          <Field key={b} label={t(`billType.${b}`)} hint={t("onePointPerLine")} error={checks.error(`terms.${b}`)}>
            {(a) => (
              <Textarea
                {...a}
                rows={4}
                value={form.terms[b] ?? ""}
                onChange={(e) => {
                  setForm((f) => ({ ...f, terms: { ...f.terms, [b]: e.target.value } }));
                  checks.clear(`terms.${b}`);
                }}
              />
            )}
          </Field>
        ))}
      </Card>
    </form>
  );
}

/**
 * A big photo-sized logo is drawn down to 512 px (sharp enough for a printed bill, a fraction of
 * the download on every page). SVGs and logos already that small are kept as they are.
 */
async function shrinkLogo(file: File, max = 512): Promise<Blob> {
  if (file.type === "image/svg+xml" || typeof createImageBitmap !== "function") return file;
  const bitmap = await createImageBitmap(file).catch(() => null);
  if (!bitmap) return file;
  const scale = Math.min(1, max / Math.max(bitmap.width, bitmap.height));
  if (scale === 1 && file.size <= 100 * 1024) return file;
  const canvas = document.createElement("canvas");
  canvas.width = Math.round(bitmap.width * scale);
  canvas.height = Math.round(bitmap.height * scale);
  canvas.getContext("2d")?.drawImage(bitmap, 0, 0, canvas.width, canvas.height);
  // WebP keeps a transparent background and is much smaller than PNG.
  const blob = await new Promise<Blob | null>((resolve) => canvas.toBlob(resolve, "image/webp", 0.9));
  return blob && blob.size < file.size ? blob : file;
}
