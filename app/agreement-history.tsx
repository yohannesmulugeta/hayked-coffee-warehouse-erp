"use client";

import { useEffect, useState } from "react";
import { createSupabaseClient } from "@/lib/supabase/client";

type AgreementVersion = {
  id: string;
  version: number;
  action: "BASELINE" | "CREATED" | "UPDATED";
  recorded_at: string;
  terms: {
    agreement_number: string;
    effective_from: string;
    effective_to: string | null;
    tariff_version: string;
    default_bag_weight_kg: number;
    status: string;
  };
};

export function AgreementHistory({ agreementId }: { agreementId: string }) {
  const [versions, setVersions] = useState<AgreementVersion[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");

  useEffect(() => {
    let active = true;
    async function load() {
      try {
        const result = await createSupabaseClient()
          .from("agreement_change_history")
          .select("id,version,action,recorded_at,terms")
          .eq("agreement_id", agreementId)
          .order("version", { ascending: false });
        if (result.error) throw result.error;
        if (active) setVersions(result.data as AgreementVersion[]);
      } catch {
        if (active) setError("Agreement history could not be loaded. Reopen the agreement to retry.");
      } finally {
        if (active) setLoading(false);
      }
    }
    void load();
    return () => { active = false; };
  }, [agreementId]);

  return <section className="detail-section">
    <h3>Agreement change history</h3>
    {loading ? <p role="status">Loading agreement history…</p>
      : error ? <p role="alert">{error}</p>
        : versions.length === 0 ? <p>No term snapshots have been recorded.</p>
          : versions.map((version) => <article className="agreement-history-entry" key={version.id}>
            <strong>Version {version.version} · {version.terms.agreement_number}</strong>
            <p>{version.action === "BASELINE" ? "Terms at history setup" : version.action === "CREATED" ? "Agreement created" : "Terms updated"} · {new Date(version.recorded_at).toLocaleString()}</p>
            <dl>
              <div><dt>Period</dt><dd>{version.terms.effective_from} to {version.terms.effective_to ?? "Open-ended"}</dd></div>
              <div><dt>Price reference</dt><dd>{version.terms.tariff_version}</dd></div>
              <div><dt>Billing bag weight</dt><dd>{Number(version.terms.default_bag_weight_kg).toLocaleString()} kg</dd></div>
              <div><dt>Status</dt><dd>{version.terms.status}</dd></div>
            </dl>
          </article>)}
  </section>;
}
