variable "azure_dr_static_eip_allocations" {
  description = "Retained EIP allocation IDs for a parallel Azure DR NLB, keyed by public_1 and public_2. An empty map disables it."
  type        = map(string)
  default     = {}
  nullable    = false
}

output "azure_dr_static_nlb_dns" {
  description = "DNS name to test from Azure before switching the DR endpoint."
  value       = module.seoul_vpc1.azure_dr_static_nlb_dns
}
