"use client";

import { useParams, useSearchParams } from "next/navigation";
import { OperationalRecord } from "../../../operational-record";
import type { OperationKind } from "@/lib/operation-records";

export default function RecordPage() {
  const params = useParams<{ kind: string; id: string }>();
  const search = useSearchParams();
  return <OperationalRecord kind={params.kind as OperationKind} recordId={params.id} tag={search.get("tag") === "1"} documentStage={search.get("document") ?? undefined} />;
}
