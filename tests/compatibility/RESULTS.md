# Disposable acceptance receipts

Runbook: [commands and checkpoints](LIVE.md). Same initial commit `6da684faf59ccd2560609b0d67e765187b4a659e`, separate checkouts and evidence. Skills based on `4ca182f` plus the pending routing, adapter and accounting changes. These tests exercised the workflow components under coordinator supervision, not an unattended installation or a cost comparison. Paths, raw conversations and account details are excluded.

| Check | Pi 1.10.0 + Durable 1.8.1 | Kiro CLI V3 3.13.0 |
| --- | --- | --- |
| Pinned model | Splash `meta-models/Muse-Glimmer-1.5-30B-GGUF:INT4-Q4_K`, high, 262144 context | `gpt-5.6-luna`, interactive workflows |
| 01 documentation | Exemption and merge passed without worker | Same |
| 02 helper and foundation | Ticket and downstream gate passed. Overflow found during final review. | Initial report echoed assignment-only keys and was rejected. Fresh nine-key instructions, reviewer and signed-boundary decision; overflow blocked release. Two new tests failed before repair, six passed after. Repair and foundation passed. |
| 03 seeded defect | Both axes detected it. Merge refused. Two tests failed before repair, six passed after. | Both axes detected it. Merge refused. Two tests failed before repair, nine passed after. |
| 04 display | Three focused tests passed, ticket gate passed | Same |
| Partial recovery | Budget stop on final correctness; completed ticket hash retained. Only correctness reran. | Both dual axes completed; no live interrupted Kiro delivery observed. Recovery tested offline, not a live retry claim. |
| Final | Six failing overflow controls before repair; 18/18 after. Repair, sensitive, integration and landed gate passed on `9ae0830920116251b8743b7a359e0ce3ff6e570c`. | 12/12 and both review pairs passed, final gate passed on `e2ba757e817d72cc2de010cbed0c0353b48fa0c1`. |

## Pi workers

No Kiro credits applicable. 872,462 input and 60,031 output tokens including four stopped attempts. Excludes coordinator and standalone smoke. Per-call times overlap. A disposable wrapper supplied per-call budgets to the prepared workflows.

| Ticket | Operation | Outcome | Receipt | Input | Output | ms |
| --- | --- | --- | --- | ---: | ---: | ---: |
| 02 | Implementation  | Passed | 01MABBJ89TM2FYTZ25F0V39F5P | 17451 | 1171 | 19427 |
| 02 | Review ticket | Stopped | 01MABBMRA8K9KN759RFMZPFAR4 | 29990 | 1722 | 19962 |
| 02 | Review ticket | Passed | 01MABBR95H901STB2HQ6KKA2KH | 39710 | 2823 | 24337 |
| 02 | Review foundation | Stopped | 01MABBVBEJTAZ7ZND9P1TCZDST | 32646 | 1992 | 25564 |
| 02 | Review foundation | Passed | 01MABCC27TWD79PF4A3JRSN7R6 | 35294 | 3071 | 28960 |
| 03 | Review sensitive | Passed | 01MABCFMG24Z6AZ4DTF5Z287RV/ticket | 39210 | 3319 | 38972 |
| 03 | Review sensitive | Passed | 01MABCFMG24Z6AZ4DTF5Z287RV/correctness | 31467 | 2896 | 35233 |
| 03 | Repair  | Passed | 01MABCJJ50CY9CDE66QA58EM0G | 12044 | 990 | 10697 |
| 03 | RepairReview repair | Stopped | 01MABCMDTK2AKVRTK2JWFREB9P | 59603 | 3492 | 29353 |
| 03 | RepairReview repair | Passed | 01MABEKYZA2J4Q0RJYM30GM7PC/repair | 47548 | 3253 | 31851 |
| 04 | Implementation  | Passed | 01MABEP2M3NB79PAT7F4J3YQ6Y | 15241 | 1110 | 15479 |
| 04 | Review ticket | Passed | 01MABEQM4D8E93DVS6XZVNJ62F/ticket | 40315 | 2624 | 25481 |
| run | Review sensitive | Passed | 01MABESY0PKKXCMF0Q6ENH92QM/ticket | 42858 | 2783 | 33430 |
| run | Review sensitive | Stopped | 01MABESY0PKKXCMF0Q6ENH92QM/correctness | 66321 | 4375 | 61742 |
| run | Review sensitive | Passed | 01MABGETRCA57T63BC9WDMK137/correctness | 58440 | 4750 | 52834 |
| run | Repair  | Passed | 01MABH5F796M0QEMQMPPSKFQXG | 22779 | 2587 | 28138 |
| run | RepairReview repair | Passed | 01MABH8D4BQVQKYGTXFDET4VVF/repair | 62460 | 3257 | 30240 |
| run | Review sensitive | Passed | 01MABHA4SCVM9JBAM7ZFMCCM2X/ticket | 57747 | 3529 | 49965 |
| run | Review sensitive | Passed | 01MABHA4SCVM9JBAM7ZFMCCM2X/correctness | 62618 | 3774 | 60578 |
| run | Review integration | Passed | 01MABHCBQH2EJPVAM9RZ19ZJ45/spec | 47274 | 3373 | 59165 |
| run | Review integration | Passed | 01MABHCBQH2EJPVAM9RZ19ZJ45/standards | 51446 | 3140 | 67800 |

## Kiro workflows

16 workers, 13 workflows, no fallback. 10.470669 measured credits including 0.064694 for the unsuccessful headless coordinator probe. Interactive coordinator main and auxiliary credits counted separately from workers; no double-counting of turn summaries. The 300-credit limit used operator-approved checkpoints, not hard enforcement. Durations include tool permissions and waiting; outside coordination and actual local compute costs unknown.

| Ticket | Operation | Receipt | Workers | Workflow s | Coordinator credits | Worker credits |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| 02 | Implementation  Passed | wf_bfbc8b525b5a4b9a | 1 | 162.7 | 0.298627 | 0.233715 |
| 02 | Review ticket Failed | wf_eecd6fc824d0771b | 1 | 173.9 | 0.202239 | 0.529320 |
| 02 | Review ticket Passed | wf_c6c611e3b6e78a3f | 1 | 122.8 | 0.201883 | 0.430330 |
| 02 | Repair writer Passed | wf_e138f5255b1ee33a | 1 | 45.4 | 0.204825 | 0.184519 |
| 02 | RepairReview repair Passed | wf_7bc4b1395bb79251 | 1 | 165.1 | 0.216727 | 0.787823 |
| 02 | Review foundation Passed | wf_12c924449af6089f | 1 | 50.9 | 0.205371 | 0.427887 |
| 03 | Review sensitive Passed | wf_60ce80cd31be6fc9 | 2 | 107.9 | 0.204931 | 0.813439 |
| 03 | Repair writer Passed | wf_0921a4e8954b76b3 | 1 | 17.8 | 0.298800 | 0.162257 |
| 03 | RepairReview repair Passed | wf_bd7b6291ade338f3 | 1 | 176.5 | 0.235568 | 1.054085 |
| 04 | Implementation writer Passed | wf_4ce6f3ffb9ee8c78 | 1 | 17.3 | 0.201275 | 0.171893 |
| 04 | Review ticket Passed | wf_3e36196e495557ea | 1 | 35.8 | 0.201462 | 0.346724 |
| run | Review sensitive Passed | wf_0301b77851f93e01 | 2 | 242.5 | 0.210719 | 1.290451 |
| run | Review integration Passed | wf_332e396b46f067ad | 2 | 86.6 | 0.228364 | 1.062741 |
