// k6_constant_rate.js: k6's open loop for bench/compare/compare.sh.
//
// The constant-arrival-rate executor starts RATE iterations a second for SECONDS seconds. Each
// iteration is one GET of URL. A virtual user holds one connection, and the run has CONNECTIONS
// of them, so k6 drops an iteration when every user is busy and counts it in
// `dropped_iterations`. handleSummary writes the end-of-test summary to SUMMARY as JSON, with
// the percentiles that report.py reads.
import http from "k6/http";

export const options = {
  discardResponseBodies: true,
  summaryTrendStats: ["avg", "min", "max", "p(50)", "p(99)", "p(99.9)"],
  scenarios: {
    open: {
      executor: "constant-arrival-rate",
      rate: Number(__ENV.RATE),
      timeUnit: "1s",
      duration: `${__ENV.SECONDS}s`,
      preAllocatedVUs: Number(__ENV.CONNECTIONS),
      maxVUs: Number(__ENV.CONNECTIONS),
      gracefulStop: "5s",
    },
  },
};

export default function () {
  http.get(__ENV.URL);
}

export function handleSummary(data) {
  return { [__ENV.SUMMARY]: JSON.stringify(data) };
}
