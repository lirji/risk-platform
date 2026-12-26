import { Activity, AlertOctagon, BriefcaseBusiness, Radar, RefreshCw, ShieldCheck } from 'lucide-react'
import { Link } from 'react-router-dom'
import RiskChart from '../components/RiskChart'
import { Button, DataTable, MetricCard, PageHeader, PageState, RiskBadge, SectionHeader, type TableColumn } from '../components/ui'
import { useResource } from '../hooks/useResource'
import { api } from '../services/api'
import type { Decision, PageResponse } from '../types'
import { formatDate, type DataRecord } from './pageUtils'

export default function DashboardPage() {
  const resource = useResource(['dashboard'], async () => {
    const [decisions, cases, dead] = await Promise.all([
      api<PageResponse<Decision>>('/api/v1/decisions?size=100'),
      api<DataRecord[]>('/api/v1/cases'),
      api<DataRecord[]>('/api/v1/operations/dead-events'),
    ])
    return { decisions, cases, dead }
  })
  const decisions = resource.data?.decisions.content ?? []
  const high = decisions.filter((item) => ['HIGH', 'REJECT'].includes(item.riskLevel)).length
  const openCases = resource.data?.cases.filter((item) => item.status !== 'RESOLVED').length ?? 0
  const buckets = ['LOW', 'MEDIUM', 'HIGH', 'REJECT'].map((level) => decisions.filter((item) => item.riskLevel === level).length)
  const columns: TableColumn<Decision>[] = [
    { key: 'txn', label: '交易流水', render: (row) => <span className="mono text-strong">{row.txnId}</span> },
    { key: 'source', label: '来源', render: (row) => row.sourceId },
    { key: 'risk', label: '风险', render: (row) => <RiskBadge level={row.riskLevel} /> },
    { key: 'action', label: '决策动作', render: (row) => <span className="action-label">{row.action}</span> },
    { key: 'time', label: '时间（北京时间）', align: 'right', render: (row) => formatDate(row.createdAt) },
  ]

  return <>
    <PageHeader eyebrow="COMMAND OVERVIEW" title="实时风险态势" description="风险分布按最近最多 100 条决策统计，案件和死信单独计数。" actions={<Button className={resource.refreshing ? 'is-loading' : undefined} icon={RefreshCw} aria-busy={resource.refreshing} onClick={() => void resource.reload()} disabled={resource.refreshing}>{resource.refreshing ? '正在刷新' : '刷新数据'}</Button>} />
    <PageState loading={resource.loading} error={resource.error} onRetry={() => void resource.reload()}>{resource.data && <>
      <section className="metric-grid">
        <MetricCard icon={AlertOctagon} label="高风险及拒绝" value={high} hint="占本次样本" tone="red" trend={decisions.length ? `${Math.round(high / decisions.length * 100)}%` : undefined} />
        <MetricCard icon={BriefcaseBusiness} label="未结案件" value={openCases} hint="等待分析师处置" tone="amber" />
        <MetricCard icon={Radar} label="决策样本" value={decisions.length} hint="本次返回记录" tone="green" />
        <MetricCard icon={Activity} label="死信事件" value={resource.data.dead.length} hint="需要授权重放" tone={resource.data.dead.length ? 'red' : 'blue'} />
      </section>
      <section className="dashboard-grid section-gap">
        <article className="panel panel--chart"><SectionHeader title="风险等级分布" meta={`${decisions.length} 条样本`} />{decisions.length ? <RiskChart labels={['低风险', '中风险', '高风险', '拒绝']} values={buckets} summary="最近决策按风险等级分布" /> : <p className="distribution-empty">本次未返回决策，暂无风险分布</p>}</article>
        <article className="panel health-panel">
          <SectionHeader title="处置入口" meta="本次查询" />
          <div className="risk-queues">
            <Link to="/cases"><BriefcaseBusiness size={18} />未结案件<strong>{openCases}</strong>→</Link>
            <Link to="/operations"><Activity size={18} />死信事件<strong>{resource.data.dead.length}</strong>→</Link>
            <Link to="/decisions"><ShieldCheck size={18} />全部决策<strong>{resource.data.decisions.total}</strong>→</Link>
          </div>
        </article>
      </section>
      <article className="panel section-gap"><SectionHeader title="最新风险决策" meta={`${decisions.length} 条样本`} action={<Link className="text-link" to="/decisions">查看全部</Link>} /><DataTable rows={decisions.slice(0, 7)} columns={columns} rowKey={(row) => row.decisionId} /></article>
    </>}</PageState>
  </>
}
