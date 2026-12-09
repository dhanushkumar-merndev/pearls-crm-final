"use client";

import { useTranslations } from "next-intl";
import { CopyChoice, type CopyKind } from "./copy-choice";

/** Close / Print; on bills and discharge summaries also Original / Duplicate (owner 09/12/2026). */
export function PrintToolbar({ copy }: { copy?: CopyKind | null }) {
  const t = useTranslations("print");
  return (
    <div className="toolbar">
      {copy && <CopyChoice initial={copy} />}
      <button type="button" onClick={() => window.close()}>
        {t("close")}
      </button>
      <button type="button" onClick={() => window.print()}>
        {t("print")}
      </button>
    </div>
  );
}
