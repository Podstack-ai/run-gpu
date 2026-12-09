# Run on a Podstack GPU

A GitHub Action that runs a script on a Podstack GPU as a job, streams the job's logs into the workflow, and fails the step when the job fails. The job is billed to the project the API key belongs to, per second of runtime.

```yaml
name: train
on: [push]
jobs:
  train:
    runs-on: ubuntu-latest
    steps:
      - uses: Podstack-ai/run-gpu@v1
        with:
          api-key: ${{ secrets.PODSTACK_API_KEY }}
          gpu-type: h100_80gb
          image: pytorch/pytorch:latest
          secrets: HF_TOKEN,WANDB_API_KEY
          script: |
            pip install -r requirements.txt
            python train.py --epochs 3
```

## Setup

1. In the Podstack console, open **API keys** and create a key. A key with the **jobs** scope is enough.
2. In GitHub, add it to the repository as the secret `PODSTACK_API_KEY`.

## Inputs

| Input | Default | |
|---|---|---|
| `api-key` | required | Podstack API key (`ps_live_…`). |
| `gpu-type` | required | GPU to run on, for example `h100_80gb`. |
| `script` | required | Shell script to run. |
| `image` | `pytorch/pytorch:latest` | Container image. |
| `name` | `<repo>-<run id>` | Job name. |
| `timeout-seconds` | `3600` | The job is cancelled after this. |
| `checkout` | `true` | Clone this repository at the triggering commit into `/workspace/repo` and run the script there. |
| `checkout-token` | `${{ github.token }}` | Used only to clone a private repository; GitHub expires it when the workflow ends. |
| `secrets` | | Podstack project secrets to pass as environment variables, comma-separated. |
| `wait` | `true` | `false` submits the job and returns at once. |
| `api-base` | `https://podstack.ai/api/v1` | |

## Outputs

`job-id`, `status` (`succeeded`, `failed`, `cancelled`, or `queued` when `wait` is false), and `cost-usd` when the job reports it.

Cancelling the workflow cancels the job.
