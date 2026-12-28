struct DepartmentTransferBlock: Error {
    enum Reason: Equatable {
        case taskWorkspace
        case occupied(departmentName: String)
    }

    let departmentName: String
    let workspaceName: String
    let reason: Reason
}
