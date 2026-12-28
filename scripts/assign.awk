# Input: milliseconds and file name, longest first. Assign whole files
# to hosts independently of how many VMs each host has, then balance
# this host's files across its own VMs. The usual run has just one host.
function least(load, n,    i, best) {
  best = 1
  for (i = 2; i <= n; i++) if (load[i] < load[best]) best = i
  return best
}
BEGIN {
  if (shard == "") shard = "1/1"
  split(shard, host, "/")
  if (shard !~ /^[1-9][0-9]*\/[1-9][0-9]*$/ || host[1]+0 > host[2]+0) {
    print "expected --shard INDEX/COUNT, starting at 1" > "/dev/stderr"
    exit 1
  }
}
{
  # Cap the loop at the number of files seen: unused hosts are empty.
  h = least(host_ms, NR < host[2] ? NR : host[2])
  host_ms[h] += $1 + 200
  if (h != host[1]) next
  vm = least(vm_ms, parts)
  vm_ms[vm] += $1 + 200
  print $2 > (out "/" vm ".files")
}
END {
  if (NR < host[2]) {
    print "fewer test files than hosts" > "/dev/stderr"
    exit 1
  }
}
